import Foundation
import MindMapCore

enum LegacyXmindXML {
    static func read(_ data: Data, styles: Data? = nil) throws -> [JSONObject] {
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement() else { throw MindMapArchiveError.invalidContent("Empty content.xml") }
        let styleTable = LegacyStyles(data: styles)
        return children(root, "sheet").compactMap { sheet in
            guard let central = child(sheet, "topic") else { return nil }
            var raw: JSONObject = ["class": .string("sheet"), "rootTopic": .object(topic(central, styles: styleTable))]
            raw["id"] = attr(sheet, "id").map(JSONValue.string)
            raw["title"] = child(sheet, "title")?.stringValue.map(JSONValue.string)
            raw["relationships"] = jsonList(children(child(sheet, "relationships"), "relationship").map { node in
                var result: JSONObject = [:]
                for key in ["id","end1","end2"] {
                    let target = key == "end1" ? "end1Id" : (key == "end2" ? "end2Id" : key)
                    result[target] = attr(node, key).map(JSONValue.string)
                }
                result["title"] = child(node,"title")?.stringValue.map(JSONValue.string)
                return result
            })
            return raw
        }
    }

    private static func children(_ parent: XMLElement?, _ name: String) -> [XMLElement] {
        (parent?.children ?? []).compactMap { $0 as? XMLElement }.filter { ($0.localName ?? $0.name) == name }
    }
    private static func child(_ parent: XMLElement?, _ name: String) -> XMLElement? { children(parent,name).first }
    private static func attr(_ node: XMLElement?, _ name: String) -> String? {
        node?.attributes?.first { ($0.localName ?? $0.name) == name }?.stringValue
    }

    private static func noteElement(_ notes: XMLElement, _ name: String) -> XMLElement? {
        children(notes, name).first { element in
            guard let uri = element.uri, !uri.isEmpty else { return true }
            return uri.hasPrefix("urn:xmind:xmap:xmlns:content:")
                || (name == "html" && uri == "http://www.w3.org/1999/xhtml")
        }
    }

    private static func notesPayload(_ notes: XMLElement) -> JSONObject {
        let plain = noteElement(notes, "plain")
        let html = noteElement(notes, "html")
        var result: JSONObject = [:]
        var markup: String?
        if let html {
            // Embedded XHTML needs its markup; CDATA/escaped markup needs its
            // decoded string rather than a new wrapper around literal text.
            let hasElements = (html.children ?? []).contains { $0 is XMLElement }
            markup = hasElements ? html.xmlString : (html.stringValue ?? "")
            result["html"] = .object(["content": .string(markup ?? "")])
        }
        if let plain {
            // An explicitly empty native plain node is authoritative.
            result["plain"] = .object(["content": .string(plain.stringValue ?? "")])
        } else if let markup {
            result["plain"] = .object(["content": .string(ArchiveNotes.plainText(fromHTML: markup))])
        }

        let known = [plain, html].compactMap { $0 }
        let unknownChildren = (notes.children ?? []).compactMap { $0 as? XMLElement }
            .contains { element in !known.contains { $0 === element } }
        let hasAttributes = !(notes.attributes ?? []).isEmpty
            || !(plain?.attributes ?? []).isEmpty || !(html?.attributes ?? []).isEmpty
        let structuredPlain = (plain?.children ?? []).contains { $0 is XMLElement }
        if unknownChildren || hasAttributes || structuredPlain {
            // Preserve unmodeled legacy notes metadata without interpreting it.
            // The original complete content.xml also remains an archive resource.
            result["legacyXML"] = .string(notes.xmlString)
        }
        return result
    }

    private static func topic(_ node: XMLElement, styles: LegacyStyles) -> JSONObject {
        var raw: JSONObject = ["class": .string("topic")]
        raw["id"] = attr(node,"id").map(JSONValue.string)
        raw["title"] = .string(child(node,"title")?.stringValue ?? "")
        raw["structureClass"] = attr(node,"structure-class").map(JSONValue.string)
        raw["branch"] = attr(node,"branch").map(JSONValue.string)
        raw["href"] = attr(node,"href").map(JSONValue.string)
        raw["legacyStyleId"] = attr(node,"style-id").map(JSONValue.string)
        if let style = styles.topicStyle(for: node) { raw["style"] = .object(style) }
        if let position = child(node,"position"), let x = attr(position,"x").flatMap(Double.init), let y = attr(position,"y").flatMap(Double.init) {
            raw["position"] = .object(["x":.number(x),"y":.number(y)])
        }
        let labels = children(child(node,"labels"),"label").compactMap(\.stringValue)
        if !labels.isEmpty { raw["labels"] = .array(labels.map(JSONValue.string)) }
        let markers = children(child(node,"marker-refs"),"marker-ref").compactMap { attr($0,"marker-id") }
        if !markers.isEmpty { raw["markers"] = .array(markers.map { .object(["markerId":.string($0)]) }) }
        if let notes = noteElement(node, "notes") { raw["notes"] = .object(notesPayload(notes)) }
        if let image = child(node,"img") ?? child(node,"image"), let src = attr(image,"src") {
            var info: JSONObject = ["src": .string(src)]
            for key in ["width", "height"] {
                info[key] = attr(image, key).map(JSONValue.string)
            }
            raw["image"] = .object(info)
        }
        var kids: JSONObject = [:]
        for group in children(child(node,"children"),"topics") {
            let type = attr(group,"type") ?? "attached"
            kids[type] = jsonList(children(group,"topic").map { topic($0, styles: styles) })
        }
        raw["children"] = kids.isEmpty ? nil : .object(kids)
        raw["boundaries"] = jsonList(children(child(node,"boundaries"),"boundary").map { element in
            var b: JSONObject = [:]
            b["id"] = attr(element,"id").map(JSONValue.string)
            b["range"] = attr(element,"range").map(JSONValue.string)
            b["title"] = child(element,"title")?.stringValue.map(JSONValue.string)
            return b
        })
        raw["summaries"] = jsonList(children(child(node,"summaries"),"summary").map { element in
            var s: JSONObject = [:]
            s["id"] = attr(element,"id").map(JSONValue.string)
            s["range"] = attr(element,"range").map(JSONValue.string)
            s["topicId"] = attr(element,"topic-id").map(JSONValue.string)
            return s
        })
        return raw
    }
}
