import Foundation
import MindMapCore

public extension MindMapArchive {
    /// Import a workbook from `.xmind`, `.json`, `.md`/`.markdown`, `.mmd`/`.mermaid`, `.opml`, `.txt`/`.text`, or `.mm` (FreeMind).
    static func importFile(url: URL) throws -> Workbook {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        switch ext {
        case "xmind":
            return try load(url)
        case "json":
            return try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: url))
        case "md", "markdown":
            let text = try String(contentsOf: url, encoding: .utf8)
            return importMarkdown(text, title: fallbackTitle.isEmpty ? "Imported Markdown" : fallbackTitle)
        case "mmd", "mermaid":
            let text = try String(contentsOf: url, encoding: .utf8)
            return importMermaid(text, title: fallbackTitle.isEmpty ? "Imported Mermaid" : fallbackTitle)
        case "opml":
            let data = try Data(contentsOf: url)
            return try importOPML(data, title: fallbackTitle.isEmpty ? "Imported OPML" : fallbackTitle)
        case "txt", "text":
            let text = try String(contentsOf: url, encoding: .utf8)
            return importPlainText(text, title: fallbackTitle.isEmpty ? "Imported Outline" : fallbackTitle)
        case "mm":
            let data = try Data(contentsOf: url)
            return try importFreeMind(data, title: fallbackTitle.isEmpty ? "Imported FreeMind" : fallbackTitle)
        default:
            throw MindMapArchiveError.invalidContent("Unsupported import format: .\(ext)")
        }
    }

    static func importMarkdown(_ text: String, title: String = "Imported Map") -> Workbook {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Workbook(sheets: [Sheet(title: title, root: Topic(title: title))])
        }
        let base = Sheet(title: title, root: Topic(title: title))
        let parsed = MindCodeDSL.parse(text, language: .markdown, baseSheet: base)
        return Workbook(sheets: parsed.sheets.isEmpty ? [base] : parsed.sheets)
    }

    static func importMermaid(_ text: String, title: String = "Imported Mermaid") -> Workbook {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Workbook(sheets: [Sheet(title: title, root: Topic(title: title))])
        }
        let base = Sheet(title: title, root: Topic(title: title))
        let parsed = MindCodeDSL.parse(text, language: .mermaid, baseSheet: base)
        return Workbook(sheets: parsed.sheets.isEmpty ? [base] : parsed.sheets)
    }

    static func importOPML(_ data: Data, title: String = "Imported OPML") throws -> Workbook {
        let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let rootEl = doc.rootElement() else {
            throw MindMapArchiveError.invalidContent("OPML document is empty")
        }
        let headTitle = (try? rootEl.nodes(forXPath: "head/title").first?.stringValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let docTitle = (headTitle?.isEmpty == false ? headTitle! : title)
        let bodyOutlines = (try? rootEl.nodes(forXPath: "body/outline").compactMap { $0 as? XMLElement }) ?? []
        guard !bodyOutlines.isEmpty else {
            return Workbook(sheets: [Sheet(title: docTitle, root: Topic(title: docTitle))])
        }

        func childOutlines(of el: XMLElement) -> [XMLElement] {
            (el.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.name?.lowercased() == "outline" }
        }

        func convert(_ el: XMLElement) -> Topic {
            let text = el.attribute(forName: "text")?.stringValue
                ?? el.attribute(forName: "title")?.stringValue ?? "Topic"
            var topic = Topic(title: text)
            if let idStr = el.attribute(forName: "_id")?.stringValue, let uuid = UUID(uuidString: idStr) {
                topic.id = uuid
            }
            if let note = el.attribute(forName: "_note")?.stringValue, !note.isEmpty {
                topic.notes = note
            }
            if let url = el.attribute(forName: "url")?.stringValue ?? el.attribute(forName: "htmlUrl")?.stringValue, !url.isEmpty {
                topic.link = url
            }
            if let category = el.attribute(forName: "category")?.stringValue, !category.isEmpty {
                topic.labels = category.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            topic.children = childOutlines(of: el).map(convert)
            return topic
        }

        func isSheetWrapper(_ el: XMLElement) -> Bool {
            if el.attribute(forName: "_aexusSheet")?.stringValue?.lowercased() == "true" {
                return !childOutlines(of: el).isEmpty
            }
            let hasOwnPayload = el.attribute(forName: "_id") != nil
                || el.attribute(forName: "_note") != nil
                || el.attribute(forName: "url") != nil
                || el.attribute(forName: "htmlUrl") != nil
            if hasOwnPayload { return false }
            let kids = childOutlines(of: el)
            return !kids.isEmpty && kids.first?.attribute(forName: "_id") != nil
        }

        if bodyOutlines.allSatisfy(isSheetWrapper) {
            var sheets: [Sheet] = []
            for wrapper in bodyOutlines {
                let sheetTitle = wrapper.attribute(forName: "text")?.stringValue
                    ?? wrapper.attribute(forName: "title")?.stringValue ?? docTitle
                let kids = childOutlines(of: wrapper).map(convert)
                guard let root = kids.first else { continue }
                var sheet = Sheet(title: sheetTitle.isEmpty ? root.title : sheetTitle, root: root)
                if kids.count > 1 {
                    sheet.floating = Array(kids.dropFirst())
                }
                sheets.append(sheet)
            }
            if !sheets.isEmpty {
                return Workbook(sheets: sheets)
            }
        }

        if bodyOutlines.count == 1 {
            let root = convert(bodyOutlines[0])
            return Workbook(sheets: [Sheet(title: root.title.isEmpty ? docTitle : root.title, root: root)])
        }
        // Multiple top-level outlines: create one root with them as children.
        let children = bodyOutlines.map(convert)
        return Workbook(sheets: [Sheet(title: docTitle, root: Topic(title: docTitle, children: children))])
    }

    static func importPlainText(_ text: String, title: String = "Imported Outline") -> Workbook {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // Split multi-sheet exports separated by a `>=20` `=` divider line preceded by a blank line
        // (never directly after a non-blank sheet title line).
        let rawLines = normalized.components(separatedBy: "\n")
        var sections: [[String]] = []
        var currentSection: [String] = []
        var previousWasBlank = true
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isSheetDivider = previousWasBlank && trimmed.count >= 20 && trimmed.allSatisfy({ $0 == "=" })
            if isSheetDivider {
                if !currentSection.isEmpty {
                    sections.append(currentSection)
                    currentSection = []
                }
                previousWasBlank = true
            } else {
                currentSection.append(line)
                previousWasBlank = trimmed.isEmpty
            }
        }
        if !currentSection.isEmpty { sections.append(currentSection) }

        var sheets: [Sheet] = []
        for (sectionIdx, sectionLines) in sections.enumerated() {
            let fallback = sections.count > 1 ? "\(title) \(sectionIdx + 1)" : title
            if let sheet = parsePlainTextSheet(sectionLines, fallbackTitle: fallback) {
                sheets.append(sheet)
            }
        }
        return Workbook(sheets: sheets.isEmpty ? [Sheet(title: title, root: Topic(title: title))] : sheets)
    }

    static func importFreeMind(_ data: Data, title: String = "Imported FreeMind") throws -> Workbook {
        let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let mapEl = doc.rootElement(),
              let rootNode = (mapEl.children ?? []).compactMap({ $0 as? XMLElement }).first(where: { $0.name?.lowercased() == "node" }) else {
            throw MindMapArchiveError.invalidContent("FreeMind document contains no root <node>")
        }

        func convert(_ el: XMLElement) -> Topic {
            let text = el.attribute(forName: "TEXT")?.stringValue ?? "Topic"
            var topic = Topic(title: text)
            if let link = el.attribute(forName: "LINK")?.stringValue, !link.isEmpty {
                topic.link = link
            }
            if el.attribute(forName: "FOLDED")?.stringValue?.lowercased() == "true" {
                topic.collapsed = true
            }
            if let bg = el.attribute(forName: "BACKGROUND_COLOR")?.stringValue, !bg.isEmpty {
                topic.style.fill = bg
            }
            if let fg = el.attribute(forName: "COLOR")?.stringValue, !fg.isEmpty {
                topic.style.textColor = fg
            }
            for child in (el.children ?? []).compactMap({ $0 as? XMLElement }) {
                switch child.name?.lowercased() {
                case "node":
                    topic.children.append(convert(child))
                case "icon":
                    if let builtin = child.attribute(forName: "BUILTIN")?.stringValue, !builtin.isEmpty {
                        topic.markers.append(builtin)
                    }
                case "richcontent":
                    if child.attribute(forName: "TYPE")?.stringValue?.uppercased() == "NOTE" {
                        let rawHTML = child.xmlString
                        let plain = ArchiveNotes.plainText(fromHTML: rawHTML)
                        if !plain.isEmpty { topic.notes = plain }
                    }
                default:
                    break
                }
            }
            return topic
        }

        let root = convert(rootNode)
        return Workbook(sheets: [Sheet(title: root.title.isEmpty ? title : root.title, root: root)])
    }
}

// MARK: - Plain Text Parsing Helpers

private func parsePlainTextSheet(_ lines: [String], fallbackTitle: String) -> Sheet? {
    var sheetTitle: String? = nil
    var startIndex = 0
    // Skip leading blank lines and detect optional underlined sheet title (`Sheet\n=====`).
    while startIndex < lines.count && lines[startIndex].trimmingCharacters(in: .whitespaces).isEmpty {
        startIndex += 1
    }
    if startIndex + 1 < lines.count {
        let candidate = lines[startIndex].trimmingCharacters(in: .whitespaces)
        let underline = lines[startIndex + 1].trimmingCharacters(in: .whitespaces)
        if !candidate.isEmpty && underline.count >= 3 && (underline.allSatisfy({ $0 == "-" }) || underline.allSatisfy({ $0 == "=" })) {
            sheetTitle = candidate
            startIndex += 2
        }
    }

    var entries: [(level: Int, topic: Topic)] = []
    var spaceUnit: Int? = nil
    let usesTabs = lines[startIndex...].contains { $0.hasPrefix("\t") }

    for rawLine in lines[startIndex...] {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { continue }
        if trimmed.allSatisfy({ $0 == "=" || $0 == "-" }) && trimmed.count >= 3 { continue }
        var tabs = 0, spaces = 0
        for c in rawLine {
            if c == "\t" { tabs += 1 }
            else if c == " " { spaces += 1 }
            else { break }
        }

        // Recognize exported metadata lines (`Note:`, `Equation:`, `Callout:`, `Link:`, `Labels:`)
        // and 2-space continuation lines after a tab-indented topic so they never become phantom children.
        if !entries.isEmpty {
            let lower = trimmed.lowercased()
            if lower.hasPrefix("note:") {
                let value = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if entries[entries.count - 1].topic.notes.isEmpty {
                    entries[entries.count - 1].topic.notes = value
                } else {
                    entries[entries.count - 1].topic.notes += "\n" + value
                }
                continue
            } else if lower.hasPrefix("equation:") {
                let value = String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { entries[entries.count - 1].topic.equation = value }
                continue
            } else if lower.hasPrefix("callout:") {
                let value = String(trimmed.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    let existing = entries[entries.count - 1].topic.callout ?? ""
                    entries[entries.count - 1].topic.callout = existing.isEmpty ? value : (existing + "\n" + value)
                }
                continue
            } else if lower.hasPrefix("link:") {
                let value = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { entries[entries.count - 1].topic.link = value }
                continue
            } else if lower.hasPrefix("labels:") {
                let value = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                let parsed = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if !parsed.isEmpty { entries[entries.count - 1].topic.labels.append(contentsOf: parsed) }
                continue
            } else if usesTabs && spaces >= 2 && tabs == entries[entries.count - 1].level {
                // Legacy plain-text note line indented with `tabs + 2 spaces`.
                if entries[entries.count - 1].topic.notes.isEmpty {
                    entries[entries.count - 1].topic.notes = trimmed
                } else {
                    entries[entries.count - 1].topic.notes += "\n" + trimmed
                }
                continue
            }
        }

        let level: Int
        if tabs > 0 {
            level = tabs
        } else if spaces > 0 {
            if spaceUnit == nil { spaceUnit = spaces }
            level = max(1, spaces / max(1, spaceUnit ?? 2))
        } else {
            level = 0
        }
        let topic = parsePlainTopicLine(trimmed)
        entries.append((level, topic))
    }

    guard !entries.isEmpty else { return nil }

    // Separate level-0 floating roots (if any) from the primary root tree.
    let firstLevel = entries[0].level
    var floatingRoots: [Topic] = []
    if firstLevel == 0 {
        // Check if there are subsequent level-0 entries after the first root's subtree.
        var rootSubtrees: [[(level: Int, topic: Topic)]] = []
        var currentGroup: [(level: Int, topic: Topic)] = []
        for entry in entries {
            if entry.level == 0 && !currentGroup.isEmpty {
                rootSubtrees.append(currentGroup)
                currentGroup = [entry]
            } else {
                currentGroup.append(entry)
            }
        }
        if !currentGroup.isEmpty { rootSubtrees.append(currentGroup) }

        if rootSubtrees.count > 1 && rootSubtrees[0].count > 1 {
            // First group has children -> primary root; subsequent level-0 groups are floating topics!
            var root = rootSubtrees[0][0].topic
            root.children = buildTree(rootTitle: root.title, items: Array(rootSubtrees[0].dropFirst())).children
            for group in rootSubtrees.dropFirst() {
                var fl = group[0].topic
                if group.count > 1 {
                    fl.children = buildTree(rootTitle: fl.title, items: Array(group.dropFirst())).children
                }
                floatingRoots.append(fl)
            }
            var sheet = Sheet(title: sheetTitle ?? (root.title.isEmpty ? fallbackTitle : root.title), root: root)
            sheet.floating = floatingRoots
            return sheet
        }
    }

    let root: Topic
    if entries.count > 1 && entries[1].level == entries[0].level && entries[0].level == 0 {
        // Multiple flat level-0 items -> wrap under document title
        root = buildTree(rootTitle: sheetTitle ?? fallbackTitle, items: entries.map { ($0.level + 1, $0.topic) })
    } else {
        var first = entries[0].topic
        first.children = buildTree(rootTitle: first.title, items: Array(entries.dropFirst())).children
        root = first
    }
    return Sheet(title: sheetTitle ?? (root.title.isEmpty ? fallbackTitle : root.title), root: root)
}

private func parsePlainTopicLine(_ trimmed: String) -> Topic {
    var text = trimmed
    var task: TaskInfo? = nil
    if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
        var info = TaskInfo(); info.progress = 100; task = info
        text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces)
    } else if text.hasPrefix("[ ] ") {
        var info = TaskInfo(); info.progress = 0; task = info
        text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces)
    }
    var labels: [String] = []
    if text.hasSuffix("]"), let open = text.lastIndex(of: "["), open > text.startIndex {
        let before = text[text.index(before: open)]
        if before == " " {
            let inside = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            let parsed = inside.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !parsed.isEmpty {
                labels = parsed
                text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
            }
        }
    }
    var link: String? = nil
    if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
        let candidate = String(text[text.index(after: open)..<close])
        if candidate.contains("://") || candidate.hasPrefix("mailto:") || candidate.lowercased().hasPrefix("xmind:#") {
            link = candidate
            text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        }
    }
    if task != nil && text.hasSuffix(")"), let open = text.lastIndex(of: "("), open > text.startIndex {
        let inside = String(text[text.index(after: open)..<text.index(before: text.endIndex)]).trimmingCharacters(in: .whitespaces)
        if inside.hasSuffix("%"), let pct = Int(inside.dropLast()) {
            task?.progress = max(0, min(100, pct))
            text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        }
    }
    var topic = Topic(title: text)
    topic.task = task
    topic.link = link
    topic.labels = labels
    return topic
}

private func buildTree(rootTitle: String, items: [(level: Int, topic: Topic)]) -> Topic {
    var stack: [(level: Int, topic: Topic)] = [(0, Topic(title: rootTitle))]
    for item in items {
        let targetLevel = max(1, item.level)
        while stack.count > 1, let top = stack.last, top.level >= targetLevel {
            let popped = stack.removeLast()
            stack[stack.count - 1].topic.children.append(popped.topic)
        }
        stack.append((targetLevel, item.topic))
    }
    while stack.count > 1 {
        let popped = stack.removeLast()
        stack[stack.count - 1].topic.children.append(popped.topic)
    }
    return stack[0].topic
}
