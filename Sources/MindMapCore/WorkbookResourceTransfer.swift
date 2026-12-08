import Foundation

/// Transfers only the incoming archive resources. Existing bytes are never
/// replaced: callers merge these entries in the same transaction as the topics.
public struct WorkbookResourceTransfer: Sendable {
    public let resources: [String: Data]
    /// Exact source entry names whose destination names changed.
    public let remappedPaths: [String: String]
    private let sourcePaths: Set<String>

    public init(resources: [String: Data], existing: [String: Data]) {
        self.init(resources: resources, existing: existing, reserving: [])
    }

    /// Clipboard imports can also reserve opaque destination manifest entries.
    public init(resources: [String: Data], existing destination: Workbook) {
        self.init(resources: resources, existing: destination.resources, reserving: [],
                  avoiding: Self.manifestOnlyPaths(in: destination))
    }

    fileprivate static func manifestOnlyPaths(in workbook: Workbook) -> Set<String> {
        guard case .object(let entries)? = workbook.manifest["file-entries"] else { return [] }
        return Set(entries.keys).subtracting(workbook.resources.keys)
    }

    fileprivate init(resources incoming: [String: Data], existing: [String: Data],
                     reserving reservedPaths: Set<String>,
                     avoiding destinationReservedPaths: Set<String> = []) {
        let originalPaths = Set(incoming.keys)
        var occupiedFamilies: [String: Set<String>] = [:]
        for path in originalPaths.union(existing.keys).union(reservedPaths).union(destinationReservedPaths) {
            occupiedFamilies[Self.aliasFamily(path), default: []].insert(path)
        }

        var targetFamilies: [String: ByteFamily] = [:]
        var additionalTargetFamilies: [String: ByteFamily] = [:]
        for (path, data) in existing {
            let family = Self.aliasFamily(path)
            targetFamilies[family, default: ByteFamily(sample: data)].include(data)
            if !originalPaths.contains(path) {
                additionalTargetFamilies[family, default: ByteFamily(sample: data)].include(data)
            }
        }

        var transferred: [String: Data] = [:]
        transferred.reserveCapacity(incoming.count)
        var remapped: [String: String] = [:]
        for path in incoming.keys.sorted() {
            guard let data = incoming[path] else { continue }
            let family = Self.aliasFamily(path)
            let differentEntry = existing[path].map { $0 != data } ?? false
            // A new target alias can shadow an incoming reference even when its
            // exact entry already has identical bytes. Conversely, new incoming
            // spellings must not hijack references already in the destination.
            let shadowedByTarget = additionalTargetFamilies[family]?.differs(from: data) == true
            let shadowsTarget = existing[path] == nil && targetFamilies[family]?.differs(from: data) == true
            var destination = path
            if differentEntry || shadowedByTarget || shadowsTarget || destinationReservedPaths.contains(path) {
                var suffix = 2
                while true {
                    let candidate = Self.importPath(path, suffix: suffix)
                    let candidateFamily = Self.aliasFamily(candidate)
                    // Reserve entire alias families, including every incoming
                    // name and opaque manifest key, before allocating a suffix.
                    if !originalPaths.contains(candidate), !reservedPaths.contains(candidate),
                       !destinationReservedPaths.contains(candidate) {
                        if let members = occupiedFamilies[candidateFamily] {
                            // One batch must keep distinct source descriptors at
                            // distinct destinations, even when their bytes match.
                            if members.count == 1, members.contains(candidate), transferred[candidate] == nil,
                               let previous = existing[candidate], previous == data {
                                destination = candidate
                                break
                            }
                        } else {
                            destination = candidate
                            break
                        }
                    }
                    suffix += 1
                }
                remapped[path] = destination
            }
            occupiedFamilies[Self.aliasFamily(destination), default: []].insert(destination)
            transferred[destination] = data
        }

        resources = transferred
        remappedPaths = remapped
        sourcePaths = originalPaths
    }

    public func rewriting(_ topic: Topic) -> Topic {
        guard !remappedPaths.isEmpty else { return topic }
        return Self.visit(topic, using: replacement) ?? topic
    }

    public func rewriting(_ sheet: Sheet) -> Sheet {
        guard !remappedPaths.isEmpty else { return sheet }
        return Self.visit(sheet, using: replacement) ?? sheet
    }

    /// Move only descriptors belonging to renamed entries. If this transfer was
    /// created without manifest reservations, an existing destination descriptor
    /// stays untouched; the complete Workbook helper reserves every original key.
    public func rewriting(manifest: [String: JSONValue]) -> [String: JSONValue] {
        guard !remappedPaths.isEmpty,
              let entries = Self.object(manifest["file-entries"]) else { return manifest }
        var rewritten = entries
        var changed = false
        for source in remappedPaths.keys.sorted() {
            guard let destination = remappedPaths[source], let descriptor = entries[source],
                  entries[destination] == nil else { continue }
            rewritten.removeValue(forKey: source)
            rewritten[destination] = descriptor
            changed = true
        }
        guard changed else { return manifest }
        var result = manifest
        result["file-entries"] = .object(rewritten)
        return result
    }

    /// Collect from the same recognized fields used by rewriting. Plain notes,
    /// arbitrary vendor strings and images explicitly cleared in the model are
    /// not interpreted as attachment references.
    public static func referencedResources(in topics: [Topic],
                                          from available: [String: Data]) -> [String: Data] {
        let paths = Set(available.keys)
        var referenced: Set<String> = []
        for topic in topics {
            _ = visit(topic) { reference, kind in
                if let path = resolve(reference, kind: kind, paths: paths) { referenced.insert(path) }
                return nil
            }
        }
        return selectedResources(referenced, from: available)
    }

    /// Includes deferred native annotation children stored at sheet scope.
    public static func referencedResources(in sheet: Sheet,
                                          from available: [String: Data]) -> [String: Data] {
        let paths = Set(available.keys)
        var referenced: Set<String> = []
        _ = visit(sheet) { reference, kind in
            if let path = resolve(reference, kind: kind, paths: paths) { referenced.insert(path) }
            return nil
        }
        return selectedResources(referenced, from: available)
    }

    private struct ByteFamily {
        let sample: Data
        var hasDifferentBytes = false

        mutating func include(_ data: Data) {
            if !hasDifferentBytes, sample != data { hasDifferentBytes = true }
        }

        func differs(from data: Data) -> Bool {
            hasDifferentBytes || sample != data
        }
    }

    /// A conservative allocation-only equivalence class. Every spelling that
    /// can overlap through the reader's decode/slash fallback belongs here.
    /// Actual reference resolution below remains exact-first, single-decode.
    private static func aliasFamily(_ path: String) -> String {
        var result = path
        while true {
            let relative = String(result.drop(while: { $0 == "/" }))
            let decoded = relative.removingPercentEncoding ?? relative
            if decoded == result { return decoded }
            result = decoded
        }
    }

    private enum ReferenceKind {
        case attachment
        case image
    }
    private typealias Visitor = (String, ReferenceKind) -> String?

    private func replacement(_ reference: String, kind: ReferenceKind) -> String? {
        guard let source = Self.resolve(reference, kind: kind, paths: sourcePaths),
              let destination = remappedPaths[source] else { return nil }
        // Encode exactly once. In particular, literal percent signs must not
        // turn into escapes, and # / ? must remain part of the archive path.
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "%?#")
        guard let encoded = destination.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let result = "xap:" + encoded
        return result == reference ? nil : result
    }

    /// Matches the archive reader: exact spelling wins before a single decode,
    /// first with the original leading slashes and then without those slashes.
    private static func resolve(_ reference: String, kind: ReferenceKind,
                                paths: Set<String>) -> String? {
        let hasScheme = reference.hasPrefix("xap:")
        if case .attachment = kind, !hasScheme { return nil }
        let path = hasScheme ? String(reference.dropFirst(4)) : reference
        let relative = String(path.drop(while: { $0 == "/" }))
        for candidate in [path, relative] {
            if paths.contains(candidate) { return candidate }
            if let decoded = candidate.removingPercentEncoding, paths.contains(decoded) { return decoded }
        }
        return nil
    }

    private static func importPath(_ path: String, suffix: Int) -> String {
        let start = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        let filename = path[start...]
        if let dot = filename.lastIndex(of: "."), dot != filename.startIndex,
           path.index(after: dot) != path.endIndex {
            return String(path[..<dot]) + "-import-\(suffix)" + String(path[dot...])
        }
        return path + "-import-\(suffix)"
    }

    private static func selectedResources(_ paths: Set<String>,
                                          from available: [String: Data]) -> [String: Data] {
        var result: [String: Data] = [:]
        result.reserveCapacity(paths.count)
        for path in paths { result[path] = available[path] }
        return result
    }

    private static func object(_ value: JSONValue?) -> [String: JSONValue]? {
        guard case .object(let fields)? = value else { return nil }
        return fields
    }

    /// A nil result means the visitor left every field unchanged. Collection
    /// therefore shares the same traversal without detaching any model arrays.
    private static func visit(_ topic: Topic, using visitor: Visitor) -> Topic? {
        var result = topic
        var changed = false
        if let link = topic.link, let rewritten = visitor(link, .attachment) {
            result.link = rewritten
            changed = true
        }
        if let extras = visitNativeTopic(topic.extras, includeHref: false,
                                         includeImage: topic.image != nil, using: visitor) {
            result.extras = extras
            changed = true
        }
        for (index, child) in topic.children.enumerated() {
            if let rewritten = visit(child, using: visitor) {
                result.children[index] = rewritten
                changed = true
            }
        }
        return changed ? result : nil
    }

    private static func visit(_ sheet: Sheet, using visitor: Visitor) -> Sheet? {
        var result = sheet
        var changed = false
        if let root = visit(sheet.root, using: visitor) {
            result.root = root
            changed = true
        }
        for (index, topic) in sheet.floating.enumerated() {
            if let rewritten = visit(topic, using: visitor) {
                result.floating[index] = rewritten
                changed = true
            }
        }
        if let extras = visitSheetExtras(sheet.extras, using: visitor) {
            result.extras = extras
            changed = true
        }
        return changed ? result : nil
    }

    /// Only native topic fields have resource semantics. Opaque children never
    /// interpret private-looking import, clone or annotation carrier fields.
    private static func visitNativeTopic(_ fields: [String: JSONValue],
                                         includeHref: Bool = true, includeImage: Bool = true,
                                         using visitor: Visitor) -> [String: JSONValue]? {
        var result = fields
        var changed = false
        if includeHref, case .string(let href)? = fields["href"],
           let rewritten = visitor(href, .attachment) {
            result["href"] = .string(rewritten)
            changed = true
        }
        if includeImage, var image = object(fields["image"]),
           case .string(let source)? = image["src"],
           let rewritten = visitor(source, .image) {
            image["src"] = .string(rewritten)
            result["image"] = .object(image)
            changed = true
        }
        if var children = object(fields["children"]) {
            var childrenChanged = false
            for key in ["attached", "detached", "summary", "callout"] {
                guard case .array(let originals)? = children[key] else { continue }
                var values = originals
                var groupChanged = false
                for (index, value) in originals.enumerated() {
                    guard let child = object(value),
                          let rewritten = visitNativeTopic(child, using: visitor) else { continue }
                    values[index] = .object(rewritten)
                    groupChanged = true
                }
                if groupChanged {
                    children[key] = .array(values)
                    childrenChanged = true
                }
            }
            if childrenChanged {
                result["children"] = .object(children)
                changed = true
            }
        }
        return changed ? result : nil
    }

    private static func versionOne(_ value: JSONValue?) -> Bool {
        switch value {
        case .number(let number): return number == 1
        case .string(let text): return Double(text.replacingOccurrences(of: "pt", with: "")) == 1
        default: return false
        }
    }

    /// These are the two carriers interpreted by the archive implementation.
    /// Their displaced originals and all unknown fields remain opaque.
    private static func visitSheetExtras(_ fields: [String: JSONValue],
                                         using visitor: Visitor) -> [String: JSONValue]? {
        var result = fields
        var changed = false
        // ArchiveClonePreparation also recognizes native children at sheet scope.
        // A sheet's own href/image fields have no topic resource semantics.
        if let children = visitNativeTopic(fields, includeHref: false, includeImage: false,
                                            using: visitor) {
            result = children
            changed = true
        }
        if var imported = object(fields["__aexusArchiveImport"]),
           versionOne(imported["version"]),
           case .string("sheet")? = imported["scope"],
           object(imported["groups"]) != nil,
           let origins = object(imported["annotationOrigins"]),
           let rewritten = visitOrigins(origins, using: visitor) {
            imported["annotationOrigins"] = .object(rewritten)
            result["__aexusArchiveImport"] = .object(imported)
            changed = true
        }
        if var app = object(fields["aexus"]),
           var carrier = object(app["nativeAnnotationPayloads"]),
           case .string("org.aexus.mindmap.native-annotation-payloads")? = carrier["format"],
           versionOne(carrier["version"]),
           let origins = object(carrier["records"]),
           let rewritten = visitOrigins(origins, using: visitor) {
            carrier["records"] = .object(rewritten)
            app["nativeAnnotationPayloads"] = .object(carrier)
            result["aexus"] = .object(app)
            changed = true
        }
        return changed ? result : nil
    }

    private static func validOrigins(_ fields: [String: JSONValue]) -> Bool {
        for key in ["boundaries", "summaries"] {
            guard let group = object(fields[key]) else { return false }
            for (identifier, value) in group {
                guard UUID(uuidString: identifier) != nil, let origin = object(value),
                      case .string(let owner)? = origin["owner"], UUID(uuidString: owner) != nil,
                      object(origin["record"]) != nil else { return false }
                if let child = origin["child"], object(child) == nil { return false }
            }
        }
        return true
    }

    private static func visitOrigins(_ fields: [String: JSONValue],
                                     using visitor: Visitor) -> [String: JSONValue]? {
        guard validOrigins(fields) else { return nil }
        var result = fields
        var changed = false
        for key in ["boundaries", "summaries"] {
            guard let originals = object(fields[key]) else { continue }
            var group = originals
            var groupChanged = false
            for (identifier, value) in originals {
                guard var origin = object(value), let child = object(origin["child"]),
                      let rewritten = visitNativeTopic(child, using: visitor) else { continue }
                origin["child"] = .object(rewritten)
                group[identifier] = .object(origin)
                groupChanged = true
            }
            if groupChanged {
                result[key] = .object(group)
                changed = true
            }
        }
        return changed ? result : nil
    }
}

public extension Workbook {
    /// Return an independent import payload, not a merge with the destination.
    /// Merge the returned resources and selected manifest entries atomically with
    /// sheet insertion so Undo restores both graph contents and attachment bytes.
    func rebasingResources(against existing: [String: Data]) -> Workbook {
        rebasingResources(against: existing, avoiding: [])
    }

    /// Also preserve destination manifest entries that have no loaded bytes.
    /// Their opaque descriptors must not be displaced by an incoming resource.
    func rebasingResources(against destination: Workbook) -> Workbook {
        rebasingResources(against: destination.resources,
                          avoiding: WorkbookResourceTransfer.manifestOnlyPaths(in: destination))
    }

    private func rebasingResources(against existing: [String: Data],
                                   avoiding destinationReservedPaths: Set<String>) -> Workbook {
        let manifestPaths: Set<String>
        if case .object(let entries)? = manifest["file-entries"] {
            manifestPaths = Set(entries.keys)
        } else {
            manifestPaths = []
        }
        let transfer = WorkbookResourceTransfer(resources: resources, existing: existing,
                                                reserving: manifestPaths, avoiding: destinationReservedPaths)
        guard !transfer.remappedPaths.isEmpty else { return self }
        var result = self
        result.resources = transfer.resources
        result.sheets = sheets.map { transfer.rewriting($0) }
        result.manifest = transfer.rewriting(manifest: manifest)
        return result
    }
}
