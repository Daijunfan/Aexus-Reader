import Foundation
import XmindCore

/// Text-only renderers and escaping shared by local export formats.
/// Kept independent of CoreGraphics so the text formats stay easy to review.
enum ExportTextFormats {
    static func markdown(_ book: Workbook) -> String {
        // Markdown presents the same effective progress as the editor. Normalize
        // a value copy once; raw JSON and native archives retain authored state.
        var normalized = book
        normalized.rollUpTaskProgress()
        var out = ""
        for (i, sheet) in normalized.sheets.enumerated() {
            if i > 0 { out += "\n---\n\n" }
            let emitSheetHeading = normalized.sheets.count > 1 || sheet.title != sheet.root.displayTitle
            if emitSheetHeading {
                out += "# " + markdownInline(sheet.title) + "\n\n"
            }

            // Central topic
            let rootPrefix = emitSheetHeading ? "## " : "# "
            out += rootPrefix + formatMarkdownTopicContent(sheet.root, includeCheckbox: false) + "\n"
            appendMarkdownDetails(for: sheet.root, indent: "", to: &out)
            out += "\n"

            // Main topics (depth 1) & descendants
            for mainTopic in sheet.root.children {
                let mainPrefix = emitSheetHeading ? "### " : "## "
                out += mainPrefix + formatMarkdownTopicContent(mainTopic, includeCheckbox: false) + "\n"
                appendMarkdownDetails(for: mainTopic, indent: "", to: &out)
                if !mainTopic.children.isEmpty {
                    var stack: [(Topic, Int)] = mainTopic.children.reversed().map { ($0, 0) }
                    while let (topic, depth) = stack.popLast() {
                        let indent = String(repeating: "  ", count: depth)
                        out += indent + "- " + formatMarkdownTopicContent(topic, includeCheckbox: true) + "\n"
                        appendMarkdownDetails(for: topic, indent: indent + "  ", to: &out)
                        stack.append(contentsOf: topic.children.reversed().map { ($0, depth + 1) })
                    }
                }
                out += "\n"
            }

            // Floating topics
            if !sheet.floating.isEmpty {
                let floatHeading = emitSheetHeading ? "### Floating Topics\n\n" : "## Floating Topics\n\n"
                out += floatHeading
                var stack: [(Topic, Int)] = sheet.floating.reversed().map { ($0, 0) }
                while let (topic, depth) = stack.popLast() {
                    let indent = String(repeating: "  ", count: depth)
                    out += indent + "- " + formatMarkdownTopicContent(topic, includeCheckbox: true) + "\n"
                    appendMarkdownDetails(for: topic, indent: indent + "  ", to: &out)
                    stack.append(contentsOf: topic.children.reversed().map { ($0, depth + 1) })
                }
                out += "\n"
            }
        }
        return out
    }

    private static func formatMarkdownTopicContent(_ topic: Topic, includeCheckbox: Bool) -> String {
        var line = ""
        if includeCheckbox, let task = topic.task {
            let pct = max(0, min(100, task.progress))
            line += pct >= 100 ? "[x] " : "[ ] "
        }
        let escapedTitle = markdownInline(topic.displayTitle)
        if let rawLink = topic.link?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLink.isEmpty {
            let safeURL = markdownURL(rawLink)
            let label = escapedTitle.isEmpty ? "Link" : escapedTitle
            line += "[\(label)](\(safeURL))"
        } else {
            line += escapedTitle
        }
        if !topic.labels.isEmpty {
            line += " (" + topic.labels.map(markdownInline).joined(separator: ", ") + ")"
        }
        if let task = topic.task {
            let pct = max(0, min(100, task.progress))
            var taskParts: [String] = ["\(pct)%"]
            if let due = task.due?.trimmingCharacters(in: .whitespacesAndNewlines), !due.isEmpty {
                taskParts.append("due: \(due)")
            }
            let assignee = task.assignee.trimmingCharacters(in: .whitespacesAndNewlines)
            if !assignee.isEmpty {
                taskParts.append("@\(markdownInline(assignee))")
            }
            line += " [" + taskParts.joined(separator: ", ") + "]"
        }
        return line
    }

    private static func appendMarkdownDetails(for topic: Topic, indent: String, to out: inout String) {
        if !topic.notes.isEmpty {
            for line in topic.notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
                if line.isEmpty {
                    out += indent + ">\n"
                } else {
                    out += indent + "> " + line + "\n"
                }
            }
        }
        if let equation = topic.equation?.trimmingCharacters(in: .whitespacesAndNewlines), !equation.isEmpty {
            let unwrapped = unwrapLatexDelimiters(equation)
            out += indent + "$$\n" + indent + unwrapped + "\n" + indent + "$$\n"
        }
        if let callout = topic.callout?.trimmingCharacters(in: .whitespacesAndNewlines), !callout.isEmpty {
            let lines = callout.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
            for (idx, line) in lines.enumerated() {
                if idx == 0 {
                    out += indent + "> **Callout:** " + line + "\n"
                } else {
                    out += indent + "> " + line + "\n"
                }
            }
        }
    }

    private static func unwrapLatexDelimiters(_ equation: String) -> String {
        if equation.hasPrefix("$$") && equation.hasSuffix("$$") && equation.count >= 4 {
            return String(equation.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if equation.hasPrefix("$") && equation.hasSuffix("$") && equation.count >= 2 && !equation.hasPrefix("$$") {
            return String(equation.dropFirst(1).dropLast(1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return equation
    }

    private static func markdownURL(_ raw: String) -> String {
        raw.replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }

    /// Escape only inline Markdown delimiters that would break headings/links/emphasis.
    /// Never escape `.`, `-`, `\`, `+`, `!`, `(`, `)`, `#`, `{`, `}`, `~` in normal prose.
    private static func markdownInline(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        for c in input {
            if c.isNewline { result += " "; continue }
            if "`*[]<>|".contains(c) { result.append("\\") }
            result.append(c)
        }
        return result
    }

    static func plainText(_ book: Workbook) -> String {
        var normalized = book
        normalized.rollUpTaskProgress()
        var out = ""
        for (i, sheet) in normalized.sheets.enumerated() {
            if i > 0 { out += "\n========================================\n\n" }
            if normalized.sheets.count > 1 || sheet.title != sheet.root.displayTitle {
                out += sheet.title + "\n" + String(repeating: "-", count: max(3, min(40, sheet.title.count))) + "\n\n"
            }
            var stack: [(Topic, Int)] = sheet.floating.reversed().map { ($0, 0) }
            stack.append((sheet.root, 0))
            while let (topic, depth) = stack.popLast() {
                let indent = String(repeating: "\t", count: depth)
                var line = indent + topic.displayTitle.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
                if let task = topic.task {
                    let pct = max(0, min(100, task.progress))
                    line = indent + (pct >= 100 ? "[x] " : "[ ] ") + topic.displayTitle.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ") + " (\(pct)%)"
                }
                if let link = topic.link, !link.isEmpty { line += " <\(link)>" }
                if !topic.labels.isEmpty { line += " [" + topic.labels.joined(separator: ", ") + "]" }
                out += line + "\n"
                if !topic.notes.isEmpty {
                    for noteLine in topic.notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
                        out += indent + "  Note: " + noteLine + "\n"
                    }
                }
                if let eq = topic.equation, !eq.isEmpty {
                    out += indent + "  Equation: \(eq)\n"
                }
                if let callout = topic.callout, !callout.isEmpty {
                    out += indent + "  Callout: \(callout.replacingOccurrences(of: "\n", with: " "))\n"
                }
                stack.append(contentsOf: topic.children.reversed().map { ($0, depth + 1) })
            }
        }
        return out
    }

    static func html(_ book: Workbook) -> String {
        var normalized = book
        normalized.rollUpTaskProgress()
        let title = normalized.sheets.first?.root.displayTitle ?? normalized.sheets.first?.title ?? "Aexus Xmind"
        var out = """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>\(xml(title))</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif; line-height: 1.6; color: #1F2329; max-width: 820px; margin: 40px auto; padding: 0 24px; background: #FFFFFF; }
          h1 { font-size: 28px; margin-bottom: 8px; border-bottom: 2px solid #E5E7EB; padding-bottom: 8px; }
          h2 { font-size: 20px; margin-top: 28px; color: #1D2939; }
          ul { padding-left: 22px; margin: 6px 0; }
          li { margin: 4px 0; }
          .meta { font-size: 12px; color: #646A73; margin-left: 6px; }
          .label { display: inline-block; font-size: 11px; padding: 1px 6px; border-radius: 4px; background: #EEF0F3; color: #4E5969; margin-left: 4px; }
          .task { display: inline-block; font-size: 11px; padding: 1px 6px; border-radius: 4px; background: #EBF5FF; color: #2B7DE9; margin-left: 4px; }
          .task.done { background: #E8F8F0; color: #10B981; }
          blockquote { margin: 6px 0 8px 0; padding: 6px 12px; border-left: 3px solid #D0D5DD; color: #4E5969; background: #F9FAFB; border-radius: 0 6px 6px 0; }
          .callout { border-left-color: #F59E0B; background: #FFFBEB; }
          .equation { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px; background: #F4F5F7; padding: 4px 8px; border-radius: 4px; display: inline-block; margin: 4px 0; }
          hr { border: none; border-top: 1px solid #E5E7EB; margin: 36px 0; }
          a { color: #2B7DE9; text-decoration: none; }
          a:hover { text-decoration: underline; }
        </style>
        </head>
        <body>
        """
        func renderTopicInline(_ topic: Topic) {
            if let task = topic.task {
                let pct = max(0, min(100, task.progress))
                let checked = pct >= 100 ? " checked" : ""
                out += "<input type=\"checkbox\" disabled\(checked)> "
            }
            if let link = topic.link?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty {
                out += "<a href=\"\(xml(link))\">\(xml(topic.displayTitle.isEmpty ? link : topic.displayTitle))</a>"
            } else {
                out += xml(topic.displayTitle)
            }
            for label in topic.labels {
                out += "<span class=\"label\">\(xml(label))</span>"
            }
            if let task = topic.task {
                let pct = max(0, min(100, task.progress))
                var parts = ["\(pct)%"]
                if let due = task.due, !due.isEmpty { parts.append("due \(due)") }
                if !task.assignee.isEmpty { parts.append("@\(task.assignee)") }
                let cls = pct >= 100 ? "task done" : "task"
                out += "<span class=\"\(cls)\">\(xml(parts.joined(separator: " · ")))</span>"
            }
        }
        func renderTopicBlocks(_ topic: Topic) {
            if !topic.notes.isEmpty {
                let noteHTML = xml(topic.notes.replacingOccurrences(of: "\r\n", with: "\n"))
                    .replacingOccurrences(of: "\n", with: "<br/>")
                out += "<blockquote>\(noteHTML)</blockquote>\n"
            }
            if let eq = topic.equation, !eq.isEmpty {
                out += "<div><span class=\"equation\">\(xml(eq))</span></div>\n"
            }
            if let callout = topic.callout, !callout.isEmpty {
                let calloutHTML = xml(callout.replacingOccurrences(of: "\r\n", with: "\n"))
                    .replacingOccurrences(of: "\n", with: "<br/>")
                out += "<blockquote class=\"callout\"><strong>Callout:</strong> \(calloutHTML)</blockquote>\n"
            }
        }
        func renderTopicItem(_ topic: Topic) {
            out += "<li>"
            renderTopicInline(topic)
            renderTopicBlocks(topic)
            if !topic.children.isEmpty {
                out += "<ul>\n"
                for child in topic.children { renderTopicItem(child) }
                out += "</ul>\n"
            }
            out += "</li>\n"
        }

        for (idx, sheet) in normalized.sheets.enumerated() {
            if idx > 0 { out += "<hr/>\n" }
            out += "<section>\n"
            out += "<h1>"
            renderTopicInline(sheet.root)
            out += "</h1>\n"
            if sheet.title != sheet.root.displayTitle {
                out += "<p class=\"meta\">Sheet: \(xml(sheet.title))</p>\n"
            }
            renderTopicBlocks(sheet.root)
            for main in sheet.root.children {
                out += "<h2>"
                renderTopicInline(main)
                out += "</h2>\n"
                renderTopicBlocks(main)
                if !main.children.isEmpty {
                    out += "<ul>\n"
                    for child in main.children { renderTopicItem(child) }
                    out += "</ul>\n"
                }
            }
            if !sheet.floating.isEmpty {
                out += "<h2>Floating Topics</h2>\n<ul>\n"
                for floating in sheet.floating { renderTopicItem(floating) }
                out += "</ul>\n"
            }
            out += "</section>\n"
        }
        out += "</body>\n</html>\n"
        return out
    }

    static func freeMind(_ book: Workbook) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<map version=\"1.0.1\">\n"
        func openNode(_ topic: Topic, position: String? = nil) {
            out += "<node ID=\"ID_\(xml(topic.id.uuidString))\" TEXT=\"\(xml(topic.displayTitle))\""
            if let position { out += " POSITION=\"\(position)\"" }
            if let link = topic.link, !link.isEmpty { out += " LINK=\"\(xml(link))\"" }
            if topic.collapsed { out += " FOLDED=\"true\"" }
            if let fill = topic.style.fill, !fill.isEmpty { out += " BACKGROUND_COLOR=\"\(xml(fill))\"" }
            if let color = topic.style.textColor, !color.isEmpty { out += " COLOR=\"\(xml(color))\"" }
            out += ">\n"
            if !topic.notes.isEmpty {
                out += "<richcontent TYPE=\"NOTE\"><html><head/><body><p>\(xml(topic.notes))</p></body></html></richcontent>\n"
            }
            for marker in topic.markers {
                out += "<icon BUILTIN=\"\(xml(marker))\"/>\n"
            }
        }
        func emitNode(_ topic: Topic, position: String? = nil) {
            openNode(topic, position: position)
            for child in topic.children {
                emitNode(child)
            }
            out += "</node>\n"
        }
        func emitSheet(_ sheet: Sheet, position: String? = nil) {
            openNode(sheet.root, position: position)
            let half = (sheet.root.children.count + 1) / 2
            for (idx, child) in sheet.root.children.enumerated() {
                emitNode(child, position: position == nil ? (idx < half ? "right" : "left") : nil)
            }
            for floating in sheet.floating {
                emitNode(floating, position: position == nil ? "right" : nil)
            }
            out += "</node>\n"
        }
        if book.sheets.count == 1 {
            emitSheet(book.sheets[0])
        } else {
            let rootTitle = book.sheets.first?.title ?? "Workbook"
            out += "<node ID=\"ID_WORKBOOK\" TEXT=\"\(xml(rootTitle))\">\n"
            let half = (book.sheets.count + 1) / 2
            for (idx, sheet) in book.sheets.enumerated() {
                emitSheet(sheet, position: idx < half ? "right" : "left")
            }
            out += "</node>\n"
        }
        out += "</map>\n"
        return out
    }

    static func csv(_ book: Workbook) -> String {
        var normalized = book
        normalized.rollUpTaskProgress()
        func field(_ raw: String) -> String {
            let needsQuotes = raw.contains(",") || raw.contains("\"") || raw.contains("\n") || raw.contains("\r")
            if !needsQuotes { return raw }
            return "\"" + raw.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var rows: [String] = ["Sheet,Depth,Path,Title,Notes,Labels,Markers,Link,TaskProgress,TaskStart,TaskDue,TaskAssignee,Callout,Equation"]
        for sheet in normalized.sheets {
            func walk(_ topic: Topic, depth: Int, path: [String]) {
                let currentPath = path + [topic.displayTitle]
                let cols: [String] = [
                    sheet.title,
                    String(depth),
                    currentPath.joined(separator: " / "),
                    topic.displayTitle,
                    topic.notes,
                    topic.labels.joined(separator: "; "),
                    topic.markers.joined(separator: "; "),
                    topic.link ?? "",
                    topic.task.map { String(max(0, min(100, $0.progress))) } ?? "",
                    topic.task?.start ?? "",
                    topic.task?.due ?? "",
                    topic.task?.assignee ?? "",
                    topic.callout ?? "",
                    topic.equation ?? ""
                ]
                rows.append(cols.map(field).joined(separator: ","))
                for child in topic.children { walk(child, depth: depth + 1, path: currentPath) }
            }
            walk(sheet.root, depth: 0, path: [])
            for floating in sheet.floating { walk(floating, depth: 0, path: ["Floating"]) }
        }
        return rows.joined(separator: "\n") + "\n"
    }

    static func opml(_ book: Workbook) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\"><head><title>Aexus Xmind</title></head><body>\n"
        for sheet in book.sheets {
            out += "<outline text=\"\(xml(sheet.title))\" _aexusSheet=\"true\">\n"
            enum Event { case enter(Topic), leave }
            var stack: [Event] = sheet.floating.reversed().map { .enter($0) }
            stack.append(.enter(sheet.root))
            while let event = stack.popLast() {
                switch event {
                case .leave: out += "</outline>\n"
                case .enter(let topic):
                    out += "<outline text=\"\(xml(topic.displayTitle))\" _id=\"\(topic.id.uuidString)\""
                    if !topic.notes.isEmpty { out += " _note=\"\(xml(topic.notes))\"" }
                    if let link = topic.link, !link.isEmpty { out += " type=\"link\" url=\"\(xml(link))\"" }
                    if !topic.labels.isEmpty { out += " category=\"\(xml(topic.labels.joined(separator: ",")))\"" }
                    if topic.children.isEmpty { out += "/>\n" }
                    else {
                        out += ">\n"
                        stack.append(.leave)
                        stack.append(contentsOf: topic.children.reversed().map { .enter($0) })
                    }
                }
            }
            out += "</outline>\n"
        }
        return out + "</body></opml>\n"
    }

    static func mermaid(_ book: Workbook) -> String {
        // Respect sheet structure direction: Org Chart uses TD/BT, left-directed uses RL, default LR.
        let direction: String
        if let first = book.sheets.first {
            switch first.skeleton {
            case .organization, .timelineVertical, .treeTableVertical: direction = "TD"
            case .organizationUp: direction = "BT"
            case .left, .logicLeft, .bracketLeft, .treeLeft, .fishboneLeft: direction = "RL"
            default: direction = "LR"
            }
        } else {
            direction = "LR"
        }
        // Stable ASCII IDs make arbitrary Unicode titles and duplicate topic titles safe.
        var out = "flowchart \(direction)\n"
        for (sheetIndex, sheet) in book.sheets.enumerated() {
            if book.sheets.count > 1 { out += "  subgraph s\(sheetIndex)[\"\(mermaidLabel(sheet.title))\"]\n" }
            let all = sheet.allTopics
            var ids: [UUID: String] = [:]
            for (index, topic) in all.enumerated() {
                let id = "s\(sheetIndex)n\(index)"
                ids[topic.id] = id
                out += "    \(id)[\"\(mermaidLabel(topic.displayTitle))\"]\n"
            }
            for topic in all {
                guard let id = ids[topic.id] else { continue }
                for child in topic.children {
                    if let childID = ids[child.id] { out += "    \(id) --> \(childID)\n" }
                }
            }
            for relationship in sheet.relationships {
                if let a = ids[relationship.source], let b = ids[relationship.target] {
                    if relationship.title.isEmpty {
                        out += "    \(a) -.-> \(b)\n"
                    } else {
                        out += "    \(a) -.->|\"\(mermaidLabel(relationship.title))\"| \(b)\n"
                    }
                }
            }
            if book.sheets.count > 1 { out += "  end\n" }
        }
        return out
    }

    private static func mermaidLabel(_ input: String) -> String {
        var out = ""
        for c in input {
            switch c {
            case "\"": out += "#quot;"
            case "#": out += "#35;"
            case "&": out += "#38;"
            case "<": out += "#60;"
            case ">": out += "#62;"
            case "[": out += "#91;"
            case "]": out += "#93;"
            case "|": out += "#124;"
            case "\\": out += "#92;"
            default: out += c.isNewline ? "<br/>" : String(c)
            }
        }
        return out.isEmpty ? " " : out
    }

    static func xml(_ input: String) -> String {
        var result = ""
        for scalar in input.unicodeScalars {
            switch scalar.value {
            case 38: result += "&amp;"
            case 60: result += "&lt;"
            case 62: result += "&gt;"
            case 34: result += "&quot;"
            case 39: result += "&apos;"
            case 9: result += "&#9;"
            case 10: result += "&#10;"
            case 13: result += "&#13;"
            case 32...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: result.unicodeScalars.append(scalar)
            default: break
            }
        }
        return result
    }
}
