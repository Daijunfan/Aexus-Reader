import Foundation
import MindMapCore

/// Resolve explicit legacy topic style references once per document. The archive
/// loader retains styles.xml verbatim; unsupported values remain opaque.
struct LegacyStyles {
    private var topics: [String: JSONObject] = [:]

    init(data: Data?) {
        guard let data,
              let document = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]),
              let root = document.rootElement(), Self.named(root, "xmap-styles") else { return }
        var pending = [root]
        while let element = pending.popLast() {
            if Self.named(element, "style"),
               let identifier = Self.attribute(element, "id"), !identifier.isEmpty,
               topics[identifier] == nil,
               Self.attribute(element, "type").map({ $0 == "topic" }) ?? true {
                var properties: JSONObject = [:]
                for group in Self.children(element, "topic-properties") {
                    properties.merge(Self.properties(group), uniquingKeysWith: { _, local in local })
                }
                topics[identifier] = properties
            }
            pending.append(contentsOf: (element.children ?? []).compactMap { $0 as? XMLElement }.reversed())
        }
    }

    /// Explicit local values override the referenced definition. Only existing
    /// native keys on a topic itself are style attributes; IDs and links are not.
    func topicStyle(for topic: XMLElement) -> JSONObject? {
        let identifier = Self.attribute(topic, "style-id")
        var properties = identifier.flatMap { topics[$0] } ?? [:]
        for local in Self.children(topic, "style") {
            for group in Self.children(local, "topic-properties") {
                properties.merge(Self.properties(group), uniquingKeysWith: { _, local in local })
            }
        }
        for group in Self.children(topic, "topic-properties") {
            properties.merge(Self.properties(group), uniquingKeysWith: { _, local in local })
        }
        properties.merge(Self.properties(topic, knownOnly: true), uniquingKeysWith: { _, local in local })
        guard !properties.isEmpty else { return nil }
        var result: JSONObject = ["properties": .object(properties)]
        if let identifier, !identifier.isEmpty { result["id"] = .string(identifier) }
        return result
    }

    private static func named(_ element: XMLElement, _ name: String) -> Bool {
        guard (element.localName ?? element.name) == name else { return false }
        // Do not reinterpret a vendor element just because its local name agrees.
        guard let uri = element.uri, !uri.isEmpty else { return true }
        return uri.hasPrefix("urn:xmind:xmap:xmlns:style:")
            || uri.hasPrefix("urn:xmind:xmap:xmlns:content:")
    }

    private static func children(_ element: XMLElement, _ name: String) -> [XMLElement] {
        (element.children ?? []).compactMap { $0 as? XMLElement }.filter { named($0, name) }
    }

    private static func attribute(_ element: XMLElement, _ name: String) -> String? {
        element.attributes?.first { ($0.name ?? "") == name }?.stringValue
    }

    private static func properties(_ element: XMLElement, knownOnly: Bool = false) -> JSONObject {
        var result: JSONObject = [:]
        for attribute in element.attributes ?? [] {
            guard let key = propertyName(attribute), let value = attribute.stringValue else { continue }
            if knownOnly && !ArchiveNativeBaseline.topicKeys.contains(key) { continue }
            result[key] = .string(value)
        }
        return result
    }

    private static func propertyName(_ attribute: XMLNode) -> String? {
        guard let name = attribute.name, name != "xmlns", !name.hasPrefix("xmlns:") else { return nil }
        let local = attribute.localName ?? name
        if attribute.uri == "http://www.w3.org/1999/XSL/Format" { return "fo:" + local }
        if attribute.uri == "http://www.w3.org/2000/svg" { return "svg:" + local }
        // Qualified vendor fields retain their exact spelling, but a misleading
        // fo/svg prefix must not turn a foreign namespace into a modeled value.
        if let uri = attribute.uri, !uri.isEmpty,
           name.hasPrefix("fo:") || name.hasPrefix("svg:") { return nil }
        return name
    }
}
