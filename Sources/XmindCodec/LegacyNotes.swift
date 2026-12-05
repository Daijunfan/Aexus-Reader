import Foundation
import libxml2

/// Deterministic editable text for native HTML notes. Callers retain the original
/// HTML and decide whether an existing plain value, including "", takes priority.
enum ArchiveNotes {
    static func plainText(fromHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        let options: XMLNode.Options = [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]
        // Preserve well-formed documents and fragments before HTML recovery.
        // Native HTML parsing retains whitespace and empty elements that Tidy changes.
        if let text = project(html, options: options) { return text }
        let fragment = "<aexus-notes-fragment>" + html + "</aexus-notes-fragment>"
        if let text = project(fragment, options: options) { return text }
        if let text = projectHTML(html, options: options) { return text }
        // Completely unparseable notes remain available as editable source.
        return normalizedLineEndings(html).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func project(_ source: String, options: XMLNode.Options) -> String? {
        guard let document = try? XMLDocument(xmlString: source, options: options),
              let root = document.rootElement() else { return nil }
        var projection = PlainProjection()
        projection.append(root)
        return projection.text
    }

    private static func projectHTML(_ source: String, options: XMLNode.Options) -> String? {
        let byteCount = source.utf8.count
        guard byteCount <= Int(Int32.max) else { return nil }
        let htmlOptions = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue |
                                HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue)
        guard let document = source.withCString({
            htmlReadMemory($0, Int32(byteCount), nil, "UTF-8", htmlOptions)
        }) else { return nil }
        defer { xmlFreeDoc(document) }
        guard let buffer = xmlBufferCreate() else { return nil }
        defer { xmlBufferFree(buffer) }
        guard let context = xmlSaveToBuffer(buffer, "UTF-8", Int32(XML_SAVE_AS_XML.rawValue)) else {
            return nil
        }
        let saved = xmlSaveDoc(context, document)
        // Closing also flushes the buffer and must happen even when saving fails.
        let closed = xmlSaveClose(context)
        guard saved >= 0, closed >= 0, let bytes = xmlBufferContent(buffer) else { return nil }
        return project(String(cString: bytes), options: options)
    }

    private static func normalizedLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private struct ListState {
        let ordered: Bool
        var nextNumber: Int
    }

    private struct PlainProjection {
        private static let blocks: Set<String> = [
            "address", "article", "aside", "blockquote", "dd", "div", "dl", "dt",
            "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6",
            "header", "hr", "main", "nav", "p", "pre", "section", "table", "tr"
        ]
        private var output = ""
        private var pendingSpace = false
        private var pendingLineBreak = false
        private var prefixOnly = false
        private var lists: [ListState] = []

        // A trailing structural separator is never emitted. Literal newlines
        // from <br> and <pre> remain part of the editable note.
        var text: String { output }

        mutating func append(_ node: XMLNode, preformatted: Bool = false) {
            if node.kind == .text {
                appendText(node.stringValue ?? "", preformatted: preformatted)
                return
            }
            guard let element = node as? XMLElement else { return }
            let name = (element.localName ?? element.name ?? "").lowercased()
            if ["head", "script", "style", "template"].contains(name) { return }
            if name == "br" {
                lineBreak(force: true)
                return
            }
            if name == "ul" || name == "ol" {
                lineBreak()
                let start = element.attribute(forName: "start")?.stringValue
                lists.append(ListState(ordered: name == "ol", nextNumber: start.flatMap(Int.init) ?? 1))
                appendChildren(of: element, preformatted: preformatted)
                lists.removeLast()
                lineBreak()
                return
            }
            if name == "li" {
                prefixOnly = false
                lineBreak()
                let indentation = String(repeating: "  ", count: max(0, lists.count - 1))
                let marker: String
                if let index = lists.indices.last, lists[index].ordered {
                    let explicit = element.attribute(forName: "value")?.stringValue
                    let number = explicit.flatMap(Int.init) ?? lists[index].nextNumber
                    lists[index].nextNumber = number < Int.max ? number + 1 : number
                    marker = "\(number). "
                } else {
                    marker = "• "
                }
                flushLineBreak()
                output += indentation + marker
                pendingSpace = false
                prefixOnly = true
                appendChildren(of: element, preformatted: preformatted)
                prefixOnly = false
                lineBreak()
                return
            }
            let isBlock = Self.blocks.contains(name)
            let isCell = name == "td" || name == "th"
            if isBlock { lineBreak() }
            if isCell { pendingSpace = true }
            appendChildren(of: element, preformatted: preformatted || name == "pre")
            if isBlock { lineBreak() }
            if isCell { pendingSpace = true }
        }

        private mutating func appendChildren(of element: XMLElement, preformatted: Bool) {
            for child in element.children ?? [] { append(child, preformatted: preformatted) }
        }

        private mutating func appendText(_ value: String, preformatted: Bool) {
            guard !value.isEmpty else { return }
            if preformatted {
                flushSpace()
                output += ArchiveNotes.normalizedLineEndings(value)
                prefixOnly = false
                return
            }
            // HTML collapses ASCII whitespace. A decoded nonbreaking space is
            // actual content and retains its distinction from an ordinary space.
            for scalar in value.unicodeScalars {
                switch scalar.value {
                case 0x09, 0x0A, 0x0C, 0x0D, 0x20:
                    pendingSpace = true
                default:
                    flushSpace()
                    output.unicodeScalars.append(scalar)
                    prefixOnly = false
                }
            }
        }

        private mutating func flushSpace() {
            flushLineBreak()
            if pendingSpace, !output.isEmpty, output.last != "\n",
               output.last != " ", output.last != "\t" {
                output.append(" ")
            }
            pendingSpace = false
        }

        private mutating func flushLineBreak() {
            if pendingLineBreak, !output.isEmpty, output.last != "\n" { output.append("\n") }
            pendingLineBreak = false
        }

        private mutating func lineBreak(force: Bool = false) {
            pendingSpace = false
            // A paragraph inside <li> starts after its pending marker, not on a
            // separate line. List boundaries clear that state before deferring.
            if prefixOnly && !force { return }
            if force {
                flushLineBreak()
                output.append("\n")
            } else if !output.isEmpty {
                pendingLineBreak = true
            }
            prefixOnly = false
        }
    }
}
