import Foundation
import CoreGraphics
import ImageIO
import AppKit

import MindMapCore
import MindMapCodec
import MindMapUI
import enum AexusCore.StudyMindMapError

private func emitJSON<T: Encodable>(_ writeOutput: (String) -> Void, _ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    guard let text = String(data: data, encoding: .utf8) else { throw CLIError("Unable to encode JSON output", code: .failure) }
    writeOutput(text)
}

private func emitObject(_ writeOutput: (String) -> Void, _ value: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    guard let text = String(data: data, encoding: .utf8) else { throw CLIError("Unable to encode JSON output", code: .failure) }
    writeOutput(text)
}
public enum CLI {
    static func writeHelp(_ usage: String, command: String, json: Bool, quiet: Bool = false,
                          output writeOutput: (String) -> Void = { print($0) }) throws {
        if json { try emitObject(writeOutput, ["ok": true, "command": command, "usage": usage]) }
        else if !quiet { writeOutput(usage) }
    }

    /// Stable machine categories come from actual error types and domains,
    /// never from localized descriptions. Unknown failures remain deliberately broad.
    static func errorCode(for error: Error) -> CLIErrorCode {
        if let error = error as? CLIError { return error.code }
        if let error = error as? StudyMindMapError {
            switch error {
            case .revisionConflict: return .revisionConflict
            case .unavailableStudy, .unresolvedTopic: return .inputNotFound
            case .emptyScope: return .inputError
            }
        }
        if error is DecodingError { return .decodingError }
        if error is MindMapArchiveError { return .archiveError }
        if let error = error as? MindMapExport.ExportError {
            switch error {
            case .unsupportedFormat(_), .invalidScale: return .invalidArguments
            case .emptyWorkbook, .imageTooLarge: return .inputError
            case .invalidLayout, .encodingFailed: return .failure
            @unknown default: return .failure
            }
        }
        if (error as NSError).domain == "AexusMind.IPC" { return .ioError }
        if let error = error as? CocoaError {
            switch error.code {
            case .fileReadNoSuchFile: return .inputNotFound
            case .fileReadCorruptFile, .fileReadInapplicableStringEncoding, .fileReadUnknownStringEncoding:
                return .inputError
            case .propertyListReadCorrupt, .propertyListReadUnknownVersion, .propertyListReadStream:
                return .decodingError
            default:
                return error.isFileError || error.isExecutableError ? .ioError : .failure
            }
        }
        // A generic POSIX ENOENT can refer to an output directory or executable,
        // so only an explicitly identified input-read boundary may call it missing input.
        if error is POSIXError { return .ioError }
        return .failure
    }

    static func errorPayload(_ error: Error) -> [String: Any] {
        ["ok": false, "error": error.localizedDescription, "code": errorCode(for: error).rawValue]
    }

    /// ZIP subprocess errors carry text, not the original read error. Open and
    /// close once here to preserve typed missing-input errors without reading the archive.
    static func requireInputFile(_ url: URL) throws {
        do {
            let input = try FileHandle(forReadingFrom: url)
            try input.close()
        } catch {
            if let cocoa = error as? CocoaError,
               cocoa.code == .fileNoSuchFile || cocoa.code == .fileReadNoSuchFile {
                throw CLIError(error.localizedDescription, code: .inputNotFound)
            }
            if let posix = error as? POSIXError, posix.code == .ENOENT {
                throw CLIError(error.localizedDescription, code: .inputNotFound)
            }
            throw error
        }
    }

    public static func run(_ arguments: [String], output writeOutput: (String) -> Void = { print($0) }) throws {
        var args = commandArguments(arguments)
        guard let first = args.first, !["help", "--help", "-h"].contains(first.lowercased()) else {
            let console = try consoleArguments(args)
            try writeHelp(help, command: "help", json: console.json, quiet: console.quiet, output: writeOutput)
            return
        }
        guard first != "--" else { throw CLIError("Command required before --") }
        if ["--version", "version"].contains(first.lowercased()) {
            let options = try CLIOptions(Array(args.dropFirst()))
            try options.check([])
            try options.checkPositionals(maximum: 0)
            if options.has("help") {
                try writeHelp("Usage: aexus-mind version [--json] [--quiet]", command: "version",
                              json: options.has("json"), quiet: options.has("quiet"), output: writeOutput)
                return
            }
            let version = "0.11.0"
            let build = 12
            if options.has("json") {
                try emitObject(writeOutput, ["ok": true, "command": "version", "name": "Aexus Mind CLI", "version": version, "build": build])
            } else if !options.has("quiet") { writeOutput("Aexus Mind CLI \(version) (build \(build), Swift 6)") }
            return
        }
        args.removeFirst()
        let command = canonicalCommand(first, args: &args)
        let o = try CLIOptions(args)
        if o.has("help") {
            try writeHelp(help, command: command, json: o.has("json"), quiet: o.has("quiet"), output: writeOutput)
            return
        }
        switch command {
        case "new":
            try o.check(["file", "output", "title", "root", "sheet", "sheet-title", "skeleton", "theme", "background", "rainbow", "auto-balance", "free-position", "compact", "numbering"], flags: ["force"])
            try o.checkPositionals(maximum: 2)
            let url = localURL(try o.require("output", "file", at: 0))
            var sheet = Sheet.blankMindMap(title: o.value("sheet-title", "sheet") ?? "Sheet 1", centralTitle: o.value("title", "root") ?? o.arg(1) ?? "Central Topic")
            try configureSheet(&sheet, o)
            sheet.title = o.value("sheet-title", "sheet") ?? "Sheet 1"
            try write(Workbook(sheets: [sheet]), to: url, overwrite: o.has("force"))
            try result(writeOutput, o, ["file":url.path, "sheet":sheet.id.uuidString, "root":sheet.root.id.uuidString], text: sheet.root.id.uuidString)
        case "import", "apply":
            try o.check(["file", "input", "output", "format"], flags: ["force"])
            try o.checkPositionals(maximum: 2)
            let allowedImportFormats = ["json", "xmind", "md", "markdown", "mmd", "mermaid", "opml", "txt", "text", "mm", "freemind"]
            if let format = o.value("format"), !allowedImportFormats.contains(format.lowercased()) {
                throw CLIError("Import format must be one of: \(allowedImportFormats.joined(separator: ", "))")
            }
            let source = localURL(try o.require("input", "file", at: 0))
            let destination = localURL(try o.require("output", at: 1))
            try requireInputFile(source)
            let book: Workbook
            switch o.value("format")?.lowercased() {
            case "json":
                book = try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: source))
            case "xmind":
                book = try MindMapArchive.load(source)
            case "md", "markdown":
                book = MindMapArchive.importMarkdown(try String(contentsOf: source, encoding: .utf8),
                                                   title: source.deletingPathExtension().lastPathComponent)
            case "mmd", "mermaid":
                book = MindMapArchive.importMermaid(try String(contentsOf: source, encoding: .utf8),
                                                  title: source.deletingPathExtension().lastPathComponent)
            case "opml":
                book = try MindMapArchive.importOPML(try Data(contentsOf: source),
                                                   title: source.deletingPathExtension().lastPathComponent)
            case "txt", "text":
                book = MindMapArchive.importPlainText(try String(contentsOf: source, encoding: .utf8),
                                                    title: source.deletingPathExtension().lastPathComponent)
            case "mm", "freemind":
                book = try MindMapArchive.importFreeMind(try Data(contentsOf: source),
                                                       title: source.deletingPathExtension().lastPathComponent)
            default:
                book = try MindMapArchive.importFile(url: source)
            }
            try verify(book)
            try write(book, to: destination, overwrite: o.has("force") || source.standardizedFileURL == destination.standardizedFileURL)
            try result(writeOutput, o, ["file":destination.path, "sheets":book.sheets.count], text: destination.path)
        case "render":
            try renderCommand(writeOutput, o)
        case "batch":
            try batch(writeOutput, o)
        case "open":
            try o.check(["file", "input", "app"], flags: ["reveal"])
            try o.checkPositionals(maximum: 1)
            let url = try inputURL(o)
            guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError("File not found: \(url.path)", code: .inputNotFound) }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            if o.has("reveal") { proc.arguments = ["-R", url.path] }
            else if let app = o.value("app") { proc.arguments = ["-a", app, url.path] }
            else { proc.arguments = ["-b", "com.aexus.reader", url.path] }
            try proc.run(); proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { throw CLIError("Unable to open \(url.path) in the requested application", code: .failure) }
            if o.has("json") { try emitObject(writeOutput, ["ok": true, "file": url.path]) }
        case "templates", "template-show", "template-create":
            try templateCommand(writeOutput, command, o)
        case "showcase":
            try o.check(["file", "output"], flags: ["force"])
            try o.checkPositionals(maximum: 1)
            let destination = localURL(try o.require("output", "file", at: 0))
            let book = Workbook.structureShowcase()
            try verify(book)
            try write(book, to: destination, overwrite: o.has("force"))
            try result(writeOutput, o, ["ok":true, "file":destination.path, "sheets":book.sheets.count, "topics":book.sheets.reduce(0) { $0 + $1.allTopics.count }], text: destination.path)
        case "theme-list":
            try o.check([])
            guard o.positional.isEmpty else { throw CLIError("theme-list takes no file path") }
            let themes = ThemePalette.all.map { palette in
                ["id": palette.id, "name": palette.name, "canvas": palette.canvas, "root": palette.root,
                 "rootText": palette.rootText, "topicText": palette.topicText, "branches": palette.branches] as [String: Any]
            }
            if o.has("json") { try emitObject(writeOutput, themes) }
            else if !o.has("quiet") { for palette in ThemePalette.all { writeOutput("\(palette.id)\t\(palette.name)\t\(palette.canvas)") } }
        case "marker-catalog":
            try o.check([])
            guard o.positional.isEmpty else { throw CLIError("marker-catalog takes no file path") }
            let groups = MarkerCatalog.groups.map { group in
                ["id": group.id, "name": group.name, "markers": group.markers.map { ["id": $0.id, "name": $0.name] }] as [String: Any]
            }
            if o.has("json") { try emitObject(writeOutput, groups) }
            else if !o.has("quiet") {
                for group in MarkerCatalog.groups {
                    writeOutput(group.name + ": " + group.markers.map(\.id).joined(separator: ", "))
                }
            }
        case "style-list":
            try o.check([])
            guard o.positional.isEmpty else { throw CLIError("style-list takes no file path") }
            let shapes = ["rounded", "rectangle", "ellipse", "diamond", "pill", "underline", "none", "parallelogram", "hexagon", "cloud", "bracket", "callout"]
            let lines = ["curve", "straight", "elbow", "dashed"]
            let borderDashes = ["solid", "dashed", "dotted"]
            let alignments = ["left", "center", "right"]
            if o.has("json") {
                try emitObject(writeOutput, ["shapes": shapes, "lineStyles": lines, "borderDashes": borderDashes,
                                "textAlignments": alignments, "fillOpacityRange": [0, 1], "borderWidthRange": [0, 12],
                                "textToggles": ["bold", "italic", "underline", "strikethrough"]] as [String: Any])
            } else if !o.has("quiet") {
                writeOutput("Shapes: \(shapes.joined(separator: ", "))\nBranch lines: \(lines.joined(separator: ", "))")
                writeOutput("Borders: \(borderDashes.joined(separator: ", "))\nText alignment: \(alignments.joined(separator: ", "))")
                writeOutput("Fill opacity: 0...1; border width: 0...12; text toggles: bold, italic, underline, strikethrough")
            }
        case "skeletons":
            try o.check([], flags: ["details"])
            try o.checkPositionals(maximum: 0)
            if o.has("json") {
                if o.has("details") {
                    try emitObject(writeOutput, Skeleton.allCases.map { ["id": $0.rawValue, "title": $0.title, "family": $0.family, "description": $0.explanation] })
                } else { try emitJSON(writeOutput, Skeleton.allCases.map(\.rawValue)) }
            } else if !o.has("quiet") {
                for kind in Skeleton.allCases {
                    writeOutput("\(kind.rawValue)\t\(kind.title)" + (o.has("details") ? "\t\(kind.family)\t\(kind.explanation)" : ""))
                }
            }
        case "info", "sheet-list", "list", "search", "show", "dump", "validate", "layout", "geometry", "structure-list", "export", "relationship-list", "boundary-list", "summary-list", "task-list", "marker-list":
            try checkInspection(command, o)
            try inspect(writeOutput, command, o)
        case "add", "rename", "update", "remove", "move", "duplicate", "collapse", "expand", "replace", "sheet-add", "sheet-rename", "sheet-remove", "sheet-update", "sheet-duplicate", "sheet-move", "relationship-add", "relationship-update", "relationship-remove", "boundary-add", "boundary-update", "boundary-remove", "summary-add", "summary-update", "summary-remove", "add-parent", "add-sibling", "marker-add", "marker-remove", "sheet-template":
            try checkMutation(command, o)
            try modify(writeOutput, command, o)
        default: throw CLIError("Unknown command '\(first)'. Run aexus-mind help.")
        }
    }

    private static func templateMetadata(_ item: TemplateDescriptor) -> [String: Any] {
        ["id": item.id, "name": item.name, "category": item.category,
         "subtitle": item.subtitle, "skeleton": item.skeleton.rawValue, "theme": item.theme,
         "sheetCount": item.sheetCount, "topicCount": item.topicCount]
    }
    private static func templateCommand(_ writeOutput: (String) -> Void, _ command: String, _ o: CLIOptions) throws {
        if command == "templates" {
            try o.check(["category", "query", "skeleton"], flags: ["recent"])
            guard o.positional.isEmpty else { throw CLIError("templates takes no file path") }
            let skeletonFilter = try o.value("skeleton").map(skeleton)
            let templates = TemplateLibrary.search(category: o.value("category"), query: o.value("query"), skeleton: skeletonFilter, recent: o.has("recent"))
            if o.has("json") { try emitObject(writeOutput, templates.map(templateMetadata)) }
            else if !o.has("quiet") {
                for item in templates { writeOutput("\(item.id)\t\(item.name)\t\(item.category)\t\(item.skeleton.rawValue)\t\(item.subtitle)") }
                if templates.isEmpty { writeOutput("No templates match the filters.") }
            }
            return
        }
        let creating = command == "template-create"
        try o.check(creating ? ["id", "file", "output", "title", "theme"] : ["id"], flags: creating ? ["force"] : [])
        let args = o.value("file") == nil ? o.positional : Array(o.positional.dropFirst())
        guard let id = o.value("id") ?? args.first, !id.isEmpty else { throw CLIError("Specify a template ID. Run aexus-mind templates.") }
        let offset = o.value("id") == nil ? 1 : 0
        guard args.count <= (creating ? offset + 1 : offset) else { throw CLIError("Unexpected positional arguments") }
        guard let item = TemplateLibrary.lookup(id) ?? TemplateLibrary.all.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw CLIError("Unknown template '\(id)'. Run aexus-mind templates --json.")
        }
        var book = item.makeWorkbook()
        try verify(book)
        var details = templateMetadata(item)
        if creating {
            guard let path = o.value("output", "file") ?? (args.indices.contains(offset) ? args[offset] : nil) else { throw CLIError("Missing destination FILE") }
            if let title = o.value("title") { book.sheets[0].root.title = title }
            if let theme = o.value("theme") {
                guard let palette = ThemePalette.named(theme) else { throw CLIError("Unknown theme '\(theme)'") }
                for index in book.sheets.indices { book.sheets[index].applyTheme(palette) }
                details["theme"] = palette.id
            }
            let url = localURL(path)
            try write(book, to: url, overwrite: o.has("force"))
            TemplateLibrary.recordUse(item.id)
            details["ok"] = true; details["file"] = url.path
            details["sheets"] = book.sheets.count
            details["topics"] = book.sheets.reduce(0) { $0 + $1.allTopics.count }
            details["root"] = book.sheets[0].root.id.uuidString
            try result(writeOutput, o, details, text: url.path)
        } else {
            details["sheets"] = book.sheets.map { ["title": $0.title, "rootTitle": $0.root.title, "skeleton": $0.skeleton.rawValue, "theme": $0.theme, "topics": $0.allTopics.count] as [String: Any] }
            details["topics"] = book.sheets.reduce(0) { $0 + $1.allTopics.count }
            if o.has("json") { try emitObject(writeOutput, details) }
            else if !o.has("quiet") {
                writeOutput("\(item.name) (\(item.id)) — \(item.category)\n\(item.subtitle)\nStructure: \(item.skeleton.title); theme: \(item.theme)")
                for sheet in book.sheets { writeOutput("• \(sheet.title): \(sheet.root.title) — \(sheet.allTopics.count) topics (\(sheet.skeleton.title))") }
            }
        }
    }
    private static func inputURL(_ o: CLIOptions) throws -> URL { localURL(try o.require("file", "input", at: 0)) }
    private static func read(_ url: URL) throws -> Workbook {
        if let binding = boundWorkbook, binding.url == url.standardizedFileURL { return binding.updated ?? binding.original }
        if url.pathExtension.lowercased() == "json" { return try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: url)) }
        try requireInputFile(url)
        return try MindMapArchive.load(url)
    }
    private static func write(_ book: Workbook, to url: URL, overwrite: Bool) throws {
        try checkStudyOutput(url)
        if let binding = boundWorkbook, binding.url == url.standardizedFileURL {
            guard overwrite else { throw CLIError("The workbook already exists. Use --force to overwrite.", code: .ioError) }
            binding.updated = book
            return
        }
        if !overwrite && FileManager.default.fileExists(atPath: url.path) { throw CLIError("File already exists: \(url.path). Use --force to overwrite.", code: .ioError) }
        if url.pathExtension.lowercased() == "json" {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(book).write(to: url, options: .atomic)
        } else { try MindMapArchive.save(book, to: url) }
    }
    private static func result(_ writeOutput: (String) -> Void, _ o: CLIOptions, _ object: [String: Any], text: String) throws {
        if o.has("json") { try emitObject(writeOutput, object) }
        else if !o.has("quiet") { writeOutput(text) }
    }
    private static func selectSheet(_ book: Workbook, _ selector: String?) throws -> Int {
        guard !book.sheets.isEmpty else { throw CLIError("Workbook contains no sheets", code: .inputError) }
        guard let selector, !selector.isEmpty else { return 0 }
        if let number = Int(selector) {
            // Validate before subtracting: Int.min - 1 would trap.
            guard number >= 0, number <= book.sheets.count else { throw CLIError("Sheet number out of range: \(selector)") }
            return number == 0 ? 0 : number - 1
        }
        let matches = book.sheets.indices.filter { book.sheets[$0].id.uuidString.caseInsensitiveCompare(selector) == .orderedSame || book.sheets[$0].foreignID == selector || book.sheets[$0].title == selector }
        guard matches.count == 1, let index = matches.first else { throw CLIError(matches.isEmpty ? "Unknown sheet: \(selector)" : "Ambiguous sheet: \(selector); use UUID") }
        return index
    }
    private static func resolve(_ selector: String, in sheet: Sheet) throws -> UUID {
        if selector.lowercased() == "root" { return sheet.root.id }
        if let uuid = UUID(uuidString: selector), sheet.find(uuid) != nil { return uuid }
        let matches = sheet.allTopics.filter { $0.foreignID == selector || $0.title == selector || (selector.count >= 6 && $0.id.uuidString.lowercased().hasPrefix(selector.lowercased())) }
        guard matches.count == 1, let match = matches.first else { throw CLIError(matches.isEmpty ? "Unknown topic: \(selector)" : "Ambiguous topic: \(selector); use UUID") }
        return match.id
    }
    private static func resolveParent(_ selector: String, in sheet: Sheet) throws -> UUID? {
        if ["floating", "none", "detached"].contains(selector.lowercased()) { return nil }
        return try resolve(selector, in: sheet)
    }
    private static func topicID(_ o: CLIOptions, _ sheet: Sheet) throws -> UUID { try resolve(o.require("id", "topic", at: 1), in: sheet) }
    private static func selectedSheets(_ book: Workbook, _ o: CLIOptions) throws -> [Sheet] {
        o.has("all") ? book.sheets : [book.sheets[try selectSheet(book, o.value("sheet"))]]
    }
    private static func sheetInfo(_ s: Sheet, number: Int) -> [String: Any] {
        ["id":s.id.uuidString, "title":s.title, "index":number, "root":s.root.id.uuidString, "rootTitle":s.root.title, "topics":s.allTopics.count, "skeleton":s.skeleton.rawValue, "theme":s.theme, "relationships":s.relationships.count, "boundaries":s.boundaries.count, "summaries":s.summaries.count]
    }
    private struct TopicRow: Encodable {
        let id: UUID
        let title: String
        let parent: UUID?
        let sheet: UUID
        let depth: Int
        let floating: Bool
        let collapsed: Bool
        let skeleton: Skeleton?
    }
    private static func rows(_ s: Sheet) -> [TopicRow] {
        var result: [TopicRow] = []
        var stack: [(Topic, UUID?, Int, Bool)] = s.floating.reversed().map { ($0, nil, 0, true) }
        stack.append((s.root, nil, 0, false))
        while let (topic, parent, depth, floating) = stack.popLast() {
            result.append(TopicRow(id: topic.id, title: topic.title, parent: parent, sheet: s.id, depth: depth, floating: floating, collapsed: topic.collapsed, skeleton: topic.skeleton))
            for child in topic.children.reversed() { stack.append((child, topic.id, depth + 1, floating)) }
        }
        return result
    }
    private static func matches(_ topic: Topic, query: String, caseSensitive: Bool) -> Bool {
        let values = [topic.title, topic.notes, topic.link ?? "", topic.callout ?? "", topic.equation ?? ""] + topic.labels + topic.markers
        return values.contains { $0.range(of: query, options: caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
    private static func checkInspection(_ command: String, _ o: CLIOptions) throws {
        var options: Set<String> = ["file", "input"]
        var flags: Set<String> = []
        switch command {
        case "list", "search", "task-list", "marker-list":
            options.insert("sheet"); flags.insert("all")
            if command == "search" { options.insert("query"); flags.insert("case-sensitive") }
        case "show": options.formUnion(["sheet", "id", "topic"])
        case "layout": options.insert("sheet"); flags.insert("geometry")
        case "geometry", "structure-list", "relationship-list", "boundary-list", "summary-list": options.insert("sheet")
        case "validate": flags.formUnion(["geometry", "strict"])
        case "export": options.formUnion(["sheet", "branch", "output", "format", "scale"]); flags.formUnion(["transparent", "force"])
        default: break
        }
        try o.check(options, flags: flags)
        try o.checkPositionals(maximum: ["search", "show", "export"].contains(command) ? 2 : 1)
        if o.has("all"), o.value("sheet") != nil { throw CLIError("Use either --all or --sheet, not both") }
    }
    private static func checkMutation(_ command: String, _ o: CLIOptions) throws {
        var options: Set<String> = ["file", "input", "output", "sheet"]
        var flags: Set<String> = ["force"]
        let topicFields: Set<String> = ["title", "text", "skeleton", "notes", "note", "notes-file", "labels", "label", "markers", "marker", "link", "href", "image", "equation", "callout", "collapsed", "position", "x", "y", "shape", "fill", "border", "text-color", "font-size", "font-name", "line-width", "line-style", "tapered", "hand-drawn", "fill-opacity", "border-width", "border-dash", "bold", "italic", "underline", "strikethrough", "text-alignment", "task", "progress", "start", "due", "assignee"]
        let sheetFields: Set<String> = ["title", "name", "root", "skeleton", "theme", "background", "rainbow", "auto-balance", "free-position", "compact", "numbering"]
        switch command {
        case "add", "duplicate":
            options.formUnion(topicFields); options.formUnion(["id", "parent", "index"]); flags.insert("detached")
            if command == "duplicate" { options.insert("topic") }
        case "update", "rename", "collapse", "expand":
            options.formUnion(topicFields); options.formUnion(["id", "topic"])
        case "remove": options.formUnion(["id", "topic"])
        case "add-parent", "add-sibling":
            options.formUnion(topicFields); options.formUnion(["id", "topic"])
        case "marker-add", "marker-remove": options.formUnion(["id", "topic", "marker", "markers"])
        case "sheet-template": options.formUnion(["id", "template", "index"])
        case "move": options.formUnion(["id", "topic", "parent", "to", "index", "position", "x", "y"]); flags.insert("detached")
        case "replace": options.formUnion(["query", "find", "replacement", "with"]); flags.insert("case-sensitive")
        case "sheet-add": options.formUnion(sheetFields); options.insert("index")
        case "sheet-rename", "sheet-update": options.formUnion(sheetFields); options.insert("id")
        case "sheet-remove": options.insert("id")
        case "sheet-duplicate": options.formUnion(["id", "title", "name", "index"])
        case "sheet-move": options.formUnion(["id", "index", "to"])
        case "relationship-add", "relationship-update": options.formUnion(["id", "source", "from", "target", "to", "title", "control1", "control2"])
        case "relationship-remove", "boundary-remove", "summary-remove": options.insert("id")
        case "boundary-add", "boundary-update", "summary-add", "summary-update": options.formUnion(["id", "topics", "title"])
        default: break
        }
        try o.check(options, flags: flags)
        let maximum = ["rename", "move", "replace", "relationship-add", "marker-add", "marker-remove"].contains(command) ? 3 : 2
        try o.checkPositionals(maximum: command == "sheet-update" ? 1 : maximum)
    }
    private static func inspect(_ writeOutput: (String) -> Void, _ command: String, _ o: CLIOptions) throws {
        let url = try inputURL(o)
        let book = try read(url)
        switch command {
        case "info", "sheet-list":
            let items = book.sheets.enumerated().map { sheetInfo($0.element, number: $0.offset + 1) }
            if o.has("json") {
                if command == "sheet-list" { try emitObject(writeOutput, items) }
                else { try emitObject(writeOutput, ["file":url.path, "sheetCount":book.sheets.count, "topicCount":book.sheets.reduce(0) { $0 + $1.allTopics.count }, "sheets":items]) }
            } else if !o.has("quiet") {
                if command == "info" { writeOutput("\(url.lastPathComponent) — \(book.sheets.count) sheet(s)") }
                for (i, sheet) in book.sheets.enumerated() { writeOutput("\(i + 1). \(sheet.title)\t\(sheet.allTopics.count) topics\t\(sheet.skeleton.rawValue)\t\(sheet.id.uuidString)") }
            }
        case "list", "search":
            let sheets = try selectedSheets(book, o)
            let query = command == "search" ? try o.require("query", at: 1) : nil
            if query == "" { throw CLIError("Search query must not be empty") }
            var output: [TopicRow] = []
            for s in sheets {
                var items = rows(s)
                if let query {
                    let matched = Set(s.allTopics.filter { matches($0, query: query, caseSensitive: o.has("case-sensitive")) }.map(\.id))
                    items = items.filter { matched.contains($0.id) }
                }
                output += items
                if !o.has("json") && !o.has("quiet") {
                    if sheets.count > 1 { writeOutput("[\(s.title)]") }
                    for row in items {
                        let indentation = command == "list" ? String(repeating: "  ", count: row.depth) : ""
                        writeOutput("\(indentation)\(row.floating && row.depth == 0 ? "◌ " : "• ")\(row.title.replacingOccurrences(of: "\n", with: "\\n"))\t\(row.id.uuidString)")
                    }
                }
            }
            if o.has("json") { try emitJSON(writeOutput, output) }
        case "task-list", "marker-list":
            let sheets = try selectedSheets(book, o)
            var items: [[String: Any]] = []
            for var sheet in sheets {
                // Present the same derived parent progress as the GUI without
                // rewriting the source workbook or changing raw dump semantics.
                if command == "task-list" { sheet.rollUpTaskProgress() }
                for topic in sheet.allTopics {
                    var item: [String: Any] = ["id":topic.id.uuidString, "title":topic.title, "sheet":sheet.id.uuidString, "sheetTitle":sheet.title]
                    if command == "task-list" {
                        guard let task = topic.task else { continue }
                        item["progress"] = task.progress; item["assignee"] = task.assignee
                        if let start = task.start { item["start"] = start }
                        if let due = task.due { item["due"] = due }
                    } else {
                        guard !topic.markers.isEmpty else { continue }
                        item["markers"] = topic.markers
                    }
                    items.append(item)
                    if !o.has("json") && !o.has("quiet") {
                        let details = command == "task-list" ? "\(topic.task!.progress)%\t\(topic.task!.assignee)" : topic.markers.joined(separator: ", ")
                        writeOutput("\(sheet.title)\t\(topic.title)\t\(details)\t\(topic.id.uuidString)")
                    }
                }
            }
            if o.has("json") { try emitObject(writeOutput, items) }
        case "dump":
            if o.has("json") || !o.has("quiet") { try emitJSON(writeOutput, book) }
        case "validate":
            try verify(book)
            var details: [String: Any] = ["valid":true, "sheets":book.sheets.count, "topics":book.sheets.reduce(0) { $0 + $1.allTopics.count }]
            let geometry = o.has("geometry") || o.has("strict")
            if geometry { details["geometry"] = try book.sheets.map(validateGeometry) }
            try result(writeOutput, o, details, text: "Valid: \(book.sheets.count) sheet(s), \(book.sheets.reduce(0) { $0 + $1.allTopics.count }) topic(s)" + (geometry ? "; geometry verified" : ""))
        case "export":
            let destination = localURL(try o.require("output", at: 1))
            try checkStudyOutput(destination)
            var format = o.value("format") ?? destination.pathExtension
            if format.lowercased() == "md" { format = "markdown" }
            guard !format.isEmpty else { throw CLIError("Specify --format or a file extension") }
            guard destination.standardizedFileURL != url.standardizedFileURL else { throw CLIError("Export destination must differ from source") }
            if !o.has("force"), FileManager.default.fileExists(atPath: destination.path) {
                throw CLIError("File already exists: \(destination.path). Use --force to overwrite.", code: .ioError)
            }
            let scale = try number(o.value("scale") ?? "1", name: "scale", minimum: 0.01, maximum: 32)
            let sheetID: UUID?
            let targetSheet: Sheet
            if let selector = o.value("sheet") {
                targetSheet = book.sheets[try selectSheet(book, selector)]
                sheetID = targetSheet.id
            } else {
                targetSheet = book.sheets[0]
                sheetID = nil
            }
            let branchID: UUID?
            if let branchSelector = o.value("branch") {
                branchID = try resolve(branchSelector, in: targetSheet)
            } else {
                branchID = nil
            }
            try MindMapExport.write(book, format: format.lowercased(), to: destination, scale: scale,
                                  transparent: o.has("transparent"), sheetID: sheetID, branchID: branchID)
            try result(writeOutput, o, ["file":destination.path, "format":format.lowercased()], text: destination.path)
        default:
            let s = book.sheets[try selectSheet(book, o.value("sheet"))]
            switch command {
            case "show":
                let id = try topicID(o, s)
                guard let topic = s.find(id) else { throw CLIError("Topic not found") }
                if o.has("json") || !o.has("quiet") { try emitJSON(writeOutput, topic) }
            case "layout", "geometry":
                let layout = MindLayout.compute(s)
                let frames = layout.frames.sorted { $0.key.uuidString < $1.key.uuidString }.map { id, r -> [String: Any] in ["id":id.uuidString,"x":r.minX,"y":r.minY,"width":r.width,"height":r.height] }
                let edges = layout.edges.map { ["parent":$0.parent.uuidString, "child":$0.child.uuidString] }
                var payload: [String: Any] = ["frames":frames,"edges":edges]
                if command == "geometry" || o.has("geometry") {
                    let scene = StructureGeometry.compute(s, layout: layout)
                    payload["connections"] = scene.connections.map(connectionJSON)
                    payload["decorations"] = scene.decorations.map(decorationJSON)
                    payload["sheet"] = s.id.uuidString
                    payload["skeleton"] = s.skeleton.rawValue
                    // Direct extrema avoid CGRect.union rounding changes caused by
                    // randomized Dictionary iteration, producing deterministic CLI JSON.
                    if let bounds = geometryBounds(layout, scene) { payload["bounds"] = bounds }
                    if !o.has("json") && !o.has("quiet") {
                        writeOutput("\(s.skeleton.title): \(frames.count) frames, \(edges.count) edges, \(scene.connections.count) paths, \(scene.decorations.count) decorations")
                        for path in scene.connections {
                            writeOutput("\(path.parent.uuidString) → \(path.child.uuidString)\t\(path.kind)\t\(path.points.map { "\($0.x),\($0.y)" }.joined(separator: " "))")
                        }
                        for decoration in scene.decorations { writeOutput("\(decoration.owner.uuidString)\t\(decoration.kind)\t\(decoration.title ?? "")") }
                    }
                } else if !o.has("json") && !o.has("quiet") {
                    writeOutput("\(frames.count) frames, \(edges.count) edges")
                    for f in frames { writeOutput("\(f["id"]!)\t\(f["x"]!),\(f["y"]!)\t\(f["width"]!)×\(f["height"]!)") }
                }
                if o.has("json") { try emitObject(writeOutput, payload) }
            case "structure-list":
                let items = structureRows(s)
                if o.has("json") { try emitObject(writeOutput, items) }
                else if !o.has("quiet") { for item in items { writeOutput("\(item["id"]!)\t\(item["effectiveSkeleton"]!)\t\(item["title"]!)") } }
            case "relationship-list":
                if o.has("json") || !o.has("quiet") { try emitJSON(writeOutput, s.relationships) }
            case "boundary-list":
                if o.has("json") || !o.has("quiet") { try emitJSON(writeOutput, s.boundaries) }
            case "summary-list":
                if o.has("json") || !o.has("quiet") { try emitJSON(writeOutput, s.summaries) }
            default: throw CLIError("Unsupported inspection command")
            }
        }
    }
    private static func pointJSON(_ p: CGPoint) -> [String: Double] { ["x": Double(p.x), "y": Double(p.y)] }
    private static func rectJSON(_ r: CGRect) -> [String: Double] { ["x": Double(r.minX), "y": Double(r.minY), "width": Double(r.width), "height": Double(r.height)] }
    private static func geometryBounds(_ layout: LayoutResult, _ scene: StructureScene) -> [String: Double]? {
        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        func include(_ p: CGPoint) {
            guard p.x.isFinite && p.y.isFinite else { return }
            minX = min(minX, p.x); minY = min(minY, p.y)
            maxX = max(maxX, p.x); maxY = max(maxY, p.y)
        }
        func includeRect(_ r: CGRect) {
            guard !r.isNull && !r.isInfinite else { return }
            include(CGPoint(x: r.minX, y: r.minY)); include(CGPoint(x: r.maxX, y: r.maxY))
        }
        for r in layout.frames.values { includeRect(r) }
        for path in scene.connections { for p in path.points { include(p) } }
        for item in scene.decorations {
            if let r = item.rect { includeRect(r) }
            for p in item.points { include(p) }
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return nil }
        return ["x": Double(minX), "y": Double(minY), "width": Double(maxX-minX), "height": Double(maxY-minY)]
    }
    private static func connectionJSON(_ path: StructureConnection) -> [String: Any] {
        ["parent": path.parent.uuidString, "child": path.child.uuidString, "kind": path.kind.rawValue, "skeleton": path.skeleton.rawValue,
         "isStructural": path.isStructural, "points": path.points.map(pointJSON)]
    }
    private static func decorationJSON(_ item: StructureDecoration) -> [String: Any] {
        var payload: [String: Any] = ["owner": item.owner.uuidString, "kind": item.kind.rawValue, "points": item.points.map(pointJSON)]
        if let rect = item.rect { payload["rect"] = rectJSON(rect) }
        if let title = item.title { payload["title"] = title }
        return payload
    }
    private static func structureRows(_ sheet: Sheet) -> [[String: Any]] {
        var rows: [[String: Any]] = []
        var stack: [(Topic, Skeleton, UUID?)] = sheet.floating.reversed().map { ($0, sheet.skeleton, nil) }
        stack.append((sheet.root, sheet.skeleton, nil))
        while let (topic, inherited, parent) = stack.popLast() {
            let effective = topic.skeleton ?? inherited
            var row: [String: Any] = ["id": topic.id.uuidString, "title": topic.title, "effectiveSkeleton": effective.rawValue, "children": topic.children.count, "collapsed": topic.collapsed]
            if let parent { row["parent"] = parent.uuidString }
            if let override = topic.skeleton { row["override"] = override.rawValue }
            rows.append(row)
            for child in topic.children.reversed() { stack.append((child, effective, topic.id)) }
        }
        return rows
    }
    private struct EdgeKey: Hashable { let parent: UUID; let child: UUID }
    private static func validateGeometry(_ sheet: Sheet) throws -> [String: Any] {
        let layout = MindLayout.compute(sheet)
        let scene = StructureGeometry.compute(sheet, layout: layout)
        func finite(_ p: CGPoint) -> Bool { p.x.isFinite && p.y.isFinite }
        func validRect(_ r: CGRect) -> Bool { !r.isNull && !r.isInfinite && finite(r.origin) && r.width.isFinite && r.height.isFinite && r.width >= 0 && r.height >= 0 }
        var visible = Set<UUID>()
        var expectedEdges = Set<EdgeKey>()
        var stack = [sheet.root] + sheet.floating
        while let topic = stack.popLast() {
            visible.insert(topic.id)
            if !topic.collapsed {
                for child in topic.children { expectedEdges.insert(.init(parent: topic.id, child: child.id)) }
                stack.append(contentsOf: topic.children)
            }
        }
        guard Set(layout.frames.keys) == visible else { throw CLIError("Visible topic/frame mismatch in '\(sheet.title)'", code: .failure) }
        for (id, frame) in layout.frames {
            guard validRect(frame), frame.width > 0, frame.height > 0 else { throw CLIError("Invalid frame for topic \(id) in '\(sheet.title)'", code: .failure) }
        }
        let edges = Set(layout.edges.map { EdgeKey(parent: $0.parent, child: $0.child) })
        guard edges == expectedEdges, edges.count == layout.edges.count else { throw CLIError("Layout edge/topology mismatch in '\(sheet.title)'", code: .failure) }
        for edge in edges {
            guard visible.contains(edge.parent), visible.contains(edge.child), edge.parent != edge.child else { throw CLIError("Invalid layout edge in '\(sheet.title)'", code: .failure) }
        }
        var covered = Set<EdgeKey>()
        for path in scene.connections {
            let edge = EdgeKey(parent: path.parent, child: path.child)
            guard edges.contains(edge), path.points.allSatisfy(finite),
                  path.kind == .cubic ? path.points.count == 4 : path.points.count >= 2 else { throw CLIError("Invalid structure connection \(path.parent) → \(path.child) in '\(sheet.title)'", code: .failure) }
            guard covered.insert(edge).inserted else { throw CLIError("Duplicate structure connection \(path.parent) → \(path.child) in '\(sheet.title)'", code: .failure) }
        }
        guard covered == edges else { throw CLIError("Missing shared structure paths in '\(sheet.title)' (\(edges.subtracting(covered).count) edges)", code: .failure) }
        for item in scene.decorations {
            guard visible.contains(item.owner), item.points.allSatisfy(finite), item.rect.map(validRect) ?? true,
                  !item.points.isEmpty || item.rect != nil else { throw CLIError("Invalid structure decoration for \(item.owner) in '\(sheet.title)'", code: .failure) }
        }
        return ["sheet": sheet.id.uuidString, "skeleton": sheet.skeleton.rawValue, "frames": layout.frames.count, "edges": layout.edges.count, "connections": scene.connections.count, "decorations": scene.decorations.count]
    }
    private struct MutationResult {
        var details: [String: Any]
        let text: String
    }

    private struct BatchOperation: Decodable {
        let args: [String]
        let alias: String?
        enum CodingKeys: String, CodingKey { case args; case alias = "as" }
        init(args: [String], alias: String? = nil) { self.args = args; self.alias = alias }
    }
    private struct BatchScript: Decodable { let operations: [BatchOperation] }

    /// Expand only exact reference tokens (or --option=REFERENCE) rather than
    /// doing global text replacement, so notes and titles retain their content.
    private static func batchArgument(_ argument: String, aliases: [String: [String: Any]]) throws -> String {
        var prefix = ""
        var value = argument
        if argument.hasPrefix("--"), let equals = argument.firstIndex(of: "=") {
            prefix = String(argument[...equals])
            value = String(argument[argument.index(after: equals)...])
        }
        if value.hasPrefix("$$") { return prefix + String(value.dropFirst()) }
        guard value.hasPrefix("$") else { return argument }
        let parts = value.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, validAlias(String(parts[0])), ["id", "sheet"].contains(parts[1]) else { return argument }
        let name = String(parts[0]), key = String(parts[1])
        guard let resolved = aliases[name]?[key] as? String else { throw CLIError("Unknown or unavailable batch reference '\(value)'") }
        return prefix + resolved
    }
    private static func validAlias(_ alias: String) -> Bool {
        guard let first = alias.first, first.isLetter || first == "_" else { return false }
        return alias.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }
    private static func batch(_ writeOutput: (String) -> Void, _ o: CLIOptions) throws {
        try o.check(["file", "input", "output", "script", "sheet"], flags: ["force", "dry-run", "strict"])
        try o.checkPositionals(maximum: 2)
        let url = try inputURL(o)
        let destination = o.value("output").map(localURL) ?? url
        let script = try o.require("script", at: 1)
        let data = script == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: localURL(script))
        let decoder = JSONDecoder()
        let operations: [BatchOperation]
        if let legacy = try? decoder.decode([[String]].self, from: data) { operations = legacy.map { BatchOperation(args: $0) } }
        else if let object = try? decoder.decode(BatchScript.self, from: data) { operations = object.operations }
        else if let array = try? decoder.decode([BatchOperation].self, from: data) { operations = array }
        else { throw CLIError("Invalid batch JSON. Expected [[String]], {\"operations\":[{\"args\":[...],\"as\":\"name\"}]} or an array of operation objects.", code: .decodingError) }
        guard !operations.isEmpty else { throw CLIError("Batch script must contain at least one edit command") }
        var book = try read(url)
        // Inherited selection is a document identity, not an array position.
        // Reordering/inserting sheets must not retarget a later operation.
        let inheritedSheetID = book.sheets[try selectSheet(book, o.value("sheet"))].id
        var results: [[String: Any]] = []
        var aliases: [String: [String: Any]] = [:]
        let hasAlias = operations.contains { $0.alias != nil }
        for (index, operation) in operations.enumerated() {
            do {
                guard let name = operation.args.first else { throw CLIError("Empty command") }
                if let alias = operation.alias {
                    guard validAlias(alias) else { throw CLIError("Invalid batch alias '\(alias)'") }
                    guard aliases[alias] == nil else { throw CLIError("Duplicate batch alias '\(alias)'") }
                }
                // Legacy array scripts are kept literal for backwards compatibility.
                var args = hasAlias ? try operation.args.dropFirst().map { try batchArgument($0, aliases: aliases) } : Array(operation.args.dropFirst())
                let command = canonicalCommand(name, args: &args)
                guard editCommands.contains(command) else { throw CLIError("Batch accepts edit commands only, not '\(name)'") }
                var options = try CLIOptions([url.path] + args)
                guard options.value("file", "input", "output") == nil else { throw CLIError("Batch subcommands must omit file and output paths") }
                if options.value("sheet") == nil {
                    guard let inheritedIndex = book.sheets.firstIndex(where: { $0.id == inheritedSheetID }) else {
                        throw CLIError("The inherited batch sheet no longer exists; specify --sheet explicitly")
                    }
                    // Convert the exact identity to its current numeric selector.
                    // Titles and foreign IDs may themselves look like UUIDs.
                    options = try CLIOptions([url.path, "--sheet", String(inheritedIndex + 1)] + args)
                }
                try checkMutation(command, options)
                var change = try mutate(command, options, book: &book)
                change.details["operation"] = index + 1
                change.details["command"] = command
                if let alias = operation.alias {
                    change.details["alias"] = alias
                    aliases[alias] = change.details
                }
                results.append(change.details)
            } catch {
                throw CLIError("Batch operation \(index + 1) failed: \(error.localizedDescription). No changes were written.", code: errorCode(for: error))
            }
        }
        book.rollUpTaskProgress()
        try verify(book)
        var payload: [String: Any] = ["ok":true, "file":destination.path, "operations":results, "dryRun":o.has("dry-run")]
        if o.has("strict") { payload["geometry"] = try book.sheets.map(validateGeometry) }
        if !o.has("dry-run") {
            try write(book, to: destination, overwrite: o.has("force") || destination.standardizedFileURL == url.standardizedFileURL)
            for change in results {
                if let templateID = change["templateID"] as? String { TemplateLibrary.recordUse(templateID) }
            }
        }
        try result(writeOutput, o, payload, text: o.has("dry-run") ? "Validated \(operations.count) operations; no changes written." : "Applied \(operations.count) operations to \(destination.path)")
    }

    private static func modify(_ writeOutput: (String) -> Void, _ command: String, _ o: CLIOptions) throws {
        let url = try inputURL(o)
        var book = try read(url)
        let destination = o.value("output").map(localURL) ?? url
        var change = try mutate(command, o, book: &book)
        book.rollUpTaskProgress()
        try verify(book)
        try write(book, to: destination, overwrite: o.has("force") || destination.standardizedFileURL == url.standardizedFileURL)
        if let templateID = change.details["templateID"] as? String { TemplateLibrary.recordUse(templateID) }
        change.details["file"] = destination.path
        try result(writeOutput, o, change.details, text: change.text)
    }

    private static func mutate(_ command: String, _ o: CLIOptions, book: inout Workbook) throws -> MutationResult {
        var index = try selectSheet(book, o.value("sheet"))
        var message = "Updated"
        var resultID: UUID?
        var resultDetails: [String: Any] = [:]
        if command.hasPrefix("sheet-") {
            switch command {
            case "sheet-template":
                let templateID = try o.require("template", "id", at: 1)
                guard let template = TemplateLibrary.lookup(templateID) ?? TemplateLibrary.all.first(where: { $0.id.caseInsensitiveCompare(templateID) == .orderedSame }) else {
                    throw CLIError("Unknown template '\(templateID)'. Run aexus-mind templates --json.")
                }
                // Template seeds already create fresh identities. Rebase media
                // against the whole target, including manifest-only descriptors.
                let incoming = template.makeWorkbook().rebasingResources(against: book)
                try verify(incoming)
                let target = try insertion(o.value("index"), count: book.sheets.count)
                let copies = incoming.sheets
                book.sheets.insert(contentsOf: copies, at: target)
                for (key, value) in incoming.resources where book.resources[key] == nil { book.resources[key] = value }
                mergeResourceManifest(incoming, into: &book)
                index = target; resultID = copies.first?.id
                resultDetails["addedSheets"] = copies.count
                resultDetails["templateID"] = template.id
                resultDetails["sheetIDs"] = copies.map { $0.id.uuidString }
                message = "Added \(copies.count) template sheet(s)"
            case "sheet-add":
                var sheet = Sheet.blankMindMap(title: o.value("title", "name") ?? o.arg(1) ?? "Sheet \(book.sheets.count + 1)", centralTitle: o.value("root") ?? "Central Topic")
                try configureSheet(&sheet, o)
                let target = try insertion(o.value("index"), count: book.sheets.count)
                book.sheets.insert(sheet, at: target)
                index = target
                resultID = sheet.id
                message = sheet.id.uuidString
            case "sheet-remove":
                guard book.sheets.count > 1 else { throw CLIError("Cannot remove the last sheet") }
                if let selected = o.value("id") ?? o.arg(1) { index = try selectSheet(book, selected) }
                let old = book.sheets.remove(at: index)
                resultID = old.id
                index = min(index, book.sheets.count - 1)
                message = "Removed sheet \(old.title)"
            case "sheet-rename", "sheet-update":
                if let selected = o.value("id") { index = try selectSheet(book, selected) }
                if command == "sheet-rename", o.value("title", "name") == nil {
                    book.sheets[index].title = try o.require("title", at: 1)
                }
                try configureSheet(&book.sheets[index], o)
                resultID = book.sheets[index].id
            case "sheet-duplicate":
                if let selected = o.value("id") ?? o.arg(1) { index = try selectSheet(book, selected) }
                let copy = reidentifySheet(book.sheets[index], title: o.value("title", "name"))
                let target = try o.value("index").map { try insertion($0, count: book.sheets.count) } ?? (index + 1)
                book.sheets.insert(copy, at: target)
                index = target
                resultID = copy.id
                message = copy.id.uuidString
            case "sheet-move":
                if let selected = o.value("id") { index = try selectSheet(book, selected) }
                guard let target = Int(try o.require("index", "to", at: 1)), book.sheets.indices.contains(target) else { throw CLIError("--index must be a zero-based sheet index") }
                let moved = book.sheets.remove(at: index)
                book.sheets.insert(moved, at: target)
                index = target
                resultID = moved.id
            default: throw CLIError("Unsupported sheet command")
            }
        } else {
            var sheet = book.sheets[index]
            switch command {
            case "add":
                var topic = Topic(title: try o.require("title", "text", at: 1))
                if let provided = o.value("id") {
                    guard let id = UUID(uuidString: provided), sheet.find(id) == nil else { throw CLIError("--id must be a new UUID") }
                    topic.id = id
                }
                try configureTopic(&topic, o)
                let parent = o.has("detached") ? nil : try resolveParent(o.value("parent") ?? "root", in: sheet)
                try insert(topic, into: &sheet, parent: parent, index: o.value("index"))
                resultID = topic.id; message = topic.id.uuidString
            case "add-parent", "add-sibling":
                let id = try topicID(o, sheet)
                var topic = Topic(title: o.value("title", "text") ?? (command == "add-parent" ? "Parent Topic" : "Topic"))
                if command == "add-parent" {
                    guard id != sheet.root.id else { throw CLIError("The central root cannot be wrapped with Add Parent") }
                    guard var child = sheet.find(id) else { throw CLIError("Topic not found") }
                    topic.position = child.position
                    child.position = nil
                    topic.children = [child]
                }
                // Explicit wrapper coordinates override the inherited anchor.
                try configureTopic(&topic, o)
                if let parent = sheet.parent(of: id), let position = sheet.find(parent)?.children.firstIndex(where: { $0.id == id }) {
                    if command == "add-parent" {
                        _ = sheet.update(parent) { container in
                            container.children[position] = topic
                            container.collapsed = false
                        }
                    } else {
                        try insert(topic, into: &sheet, parent: parent, index: String(position + 1))
                    }
                } else if let position = sheet.floating.firstIndex(where: { $0.id == id }) {
                    if command == "add-parent" { sheet.floating[position] = topic }
                    else { sheet.floating.insert(topic, at: position + 1) }
                } else if command == "add-sibling", id == sheet.root.id {
                    try insert(topic, into: &sheet, parent: id, index: nil)
                } else {
                    throw CLIError("Topic not found")
                }
                resultID = topic.id; message = topic.id.uuidString
            case "marker-add", "marker-remove":
                let id = try topicID(o, sheet)
                let markers = try strings(o.require("markers", "marker", at: 2))
                guard !markers.isEmpty else { throw CLIError("Specify at least one marker") }
                _ = sheet.update(id) { topic in
                    if command == "marker-add" {
                        for marker in markers {
                            let key = MarkerCatalog.canonical(marker)
                            if !MarkerCatalog.contains(key, in: topic.markers) {
                                topic.markers = MarkerCatalog.toggled(key, in: topic.markers)
                            }
                        }
                    } else {
                        let keys = Set(markers.map(MarkerCatalog.canonical))
                        topic.markers.removeAll { keys.contains(MarkerCatalog.canonical($0)) }
                    }
                }
                resultID = id
                resultDetails["markers"] = sheet.find(id)?.markers ?? []
            case "rename", "update", "collapse", "expand":
                let id = try topicID(o, sheet)
                guard var topic = sheet.find(id) else { throw CLIError("Topic not found") }
                if command == "rename" { topic.title = try o.require("title", "text", at: 2) }
                if command == "collapse" { topic.collapsed = true }
                if command == "expand" { topic.collapsed = false }
                try configureTopic(&topic, o)
                if id == sheet.root.id, let skeleton = topic.skeleton, o.value("skeleton") != nil { sheet.skeleton = skeleton; topic.skeleton = nil }
                _ = sheet.update(id) { $0 = topic }
                resultID = id
            case "remove":
                let id = try topicID(o, sheet)
                guard let removed = sheet.remove(id) else { throw CLIError("Cannot remove the central root topic") }
                let removedIDs = Set(removed.flattened.map(\.id))
                sheet.relationships.removeAll { removedIDs.contains($0.source) || removedIDs.contains($0.target) }
                sheet.boundaries = sheet.boundaries.compactMap { old in var copy = old; copy.topics.removeAll { removedIDs.contains($0) }; return copy.topics.isEmpty ? nil : copy }
                sheet.summaries = sheet.summaries.compactMap { old in var copy = old; copy.topics.removeAll { removedIDs.contains($0) }; return copy.topics.isEmpty ? nil : copy }
                resultID = id; resultDetails["removed"] = removedIDs.count
                message = "Removed \(removedIDs.count) topic(s)"
            case "move":
                let id = try topicID(o, sheet)
                let parent = try resolveParent(o.has("detached") ? "floating" : o.require("parent", "to", at: 2), in: sheet)
                let count = parent.flatMap { sheet.find($0)?.children.count } ?? sheet.floating.count
                let previousParent = sheet.parent(of: id)
                let sameContainer = previousParent == parent && (previousParent != nil || sheet.floating.contains { $0.id == id })
                let maxIndex = max(0, count - (sameContainer ? 1 : 0))
                let target = try o.value("index").map { try insertion($0, count: maxIndex) }
                let position = o.value("position", "x", "y") == nil && sameContainer
                    ? sheet.find(id)?.position : try coordinates(o)
                guard sheet.move(id, to: parent, index: target, position: position) else { throw CLIError("Move failed: cannot move the root, or move a topic into its own subtree") }
                if let parent { _ = sheet.update(parent) { $0.collapsed = false } }
                resultID = id
            case "duplicate":
                let id = try topicID(o, sheet)
                guard let original = sheet.find(id) else { throw CLIError("Topic not found") }
                var capsule = ArchiveClipboard.materialize(
                    ArchiveClipboard.capture(topics: [original], from: sheet)
                )
                guard var copy = capsule.root.children.first else {
                    throw CLIError("Unable to capture the topic branch", code: .failure)
                }
                clearCopiedPositions(&copy)
                if let title = o.value("title", "text") { copy.title = title }
                try configureTopic(&copy, o)
                let parent = o.has("detached") ? nil : try o.value("parent").map { try resolveParent($0, in: sheet) } ?? (id == sheet.root.id ? sheet.root.id : sheet.parent(of: id))
                // The copied branch has a new layout; old Cartesian curve points
                // must not keep its relationships anchored to the source branch.
                for index in capsule.relationships.indices {
                    capsule.relationships[index].control1 = nil
                    capsule.relationships[index].control2 = nil
                }
                // Consume any destination clone bridge before adding fresh IDs.
                // Same-document duplicates reuse the existing resource namespace.
                ArchiveClipboard.mergeNativePayload(from: capsule, into: &sheet)
                try insert(copy, into: &sheet, parent: parent, index: o.value("index"))
                sheet.relationships.append(contentsOf: capsule.relationships)
                sheet.boundaries.append(contentsOf: capsule.boundaries)
                sheet.summaries.append(contentsOf: capsule.summaries)
                resultID = copy.id; message = copy.id.uuidString
            case "replace":
                let query = try o.require("query", "find", at: 1)
                guard !query.isEmpty else { throw CLIError("Search query must not be empty") }
                let replacement = try o.require("replacement", "with", at: 2)
                var count = 0
                func replaceTitles(_ topic: inout Topic) {
                    let title = topic.title.replacingOccurrences(of: query, with: replacement, options: o.has("case-sensitive") ? [] : [.caseInsensitive])
                    if title != topic.title { topic.title = title; count += 1 }
                    for i in topic.children.indices { replaceTitles(&topic.children[i]) }
                }
                replaceTitles(&sheet.root)
                for i in sheet.floating.indices { replaceTitles(&sheet.floating[i]) }
                resultDetails["replaced"] = count; message = "Updated \(count) topic(s)"
            case "relationship-add":
                let source = try resolve(o.require("source", "from", at: 1), in: sheet)
                let target = try resolve(o.require("target", "to", at: 2), in: sheet)
                guard source != target else { throw CLIError("A relationship must connect two distinct topics") }
                var relationship = Relationship(source: source, target: target, title: o.value("title") ?? "")
                if let provided = o.value("id") {
                    guard let id = UUID(uuidString: provided), !sheet.relationships.contains(where: { $0.id == id }) else {
                        throw CLIError("--id must be a new relationship UUID")
                    }
                    relationship.id = id
                }
                if let c = o.value("control1") { relationship.control1 = try point(c, name: "control1") }
                if let c = o.value("control2") { relationship.control2 = try point(c, name: "control2") }
                sheet.relationships.append(relationship); resultID = relationship.id; message = relationship.id.uuidString
            case "relationship-update", "relationship-remove":
                let selector = try o.require("id", at: 1)
                let item = try findItem(selector, ids: sheet.relationships.map(\.id))
                resultID = sheet.relationships[item].id
                if command == "relationship-remove" { sheet.relationships.remove(at: item) }
                else {
                    var r = sheet.relationships[item]
                    if let source = o.value("source", "from") { r.source = try resolve(source, in: sheet) }
                    if let target = o.value("target", "to") { r.target = try resolve(target, in: sheet) }
                    guard r.source != r.target else { throw CLIError("A relationship must connect two distinct topics") }
                    if let title = o.value("title") { r.title = title }
                    if let c = o.value("control1") { r.control1 = isNone(c) ? nil : try point(c, name: "control1") }
                    if let c = o.value("control2") { r.control2 = isNone(c) ? nil : try point(c, name: "control2") }
                    sheet.relationships[item] = r
                }
            case "boundary-add", "summary-add":
                let ids = try topicIDs(o.require("topics", at: 1), in: sheet)
                if command == "boundary-add" {
                    var boundary = Boundary(topics: ids, title: o.value("title") ?? "")
                    if let provided = o.value("id") {
                        guard let id = UUID(uuidString: provided), !sheet.boundaries.contains(where: { $0.id == id }) else {
                            throw CLIError("--id must be a new boundary UUID")
                        }
                        boundary.id = id
                    }
                    sheet.boundaries.append(boundary); resultID = boundary.id; message = boundary.id.uuidString
                } else {
                    var summary = Summary(topics: ids, title: o.value("title") ?? "Summary")
                    if let provided = o.value("id") {
                        guard let id = UUID(uuidString: provided), !sheet.summaries.contains(where: { $0.id == id }) else {
                            throw CLIError("--id must be a new summary UUID")
                        }
                        summary.id = id
                    }
                    sheet.summaries.append(summary); resultID = summary.id; message = summary.id.uuidString
                }
            case "boundary-update", "boundary-remove":
                let item = try findItem(o.require("id", at: 1), ids: sheet.boundaries.map(\.id))
                resultID = sheet.boundaries[item].id
                if command == "boundary-remove" { sheet.boundaries.remove(at: item) }
                else {
                    let ids = try o.value("topics").map { try topicIDs($0, in: sheet) }
                    if let ids { sheet.boundaries[item].topics = ids }
                    if let title = o.value("title") { sheet.boundaries[item].title = title }
                }
            case "summary-update", "summary-remove":
                let item = try findItem(o.require("id", at: 1), ids: sheet.summaries.map(\.id))
                resultID = sheet.summaries[item].id
                if command == "summary-remove" { sheet.summaries.remove(at: item) }
                else {
                    let ids = try o.value("topics").map { try topicIDs($0, in: sheet) }
                    if let ids { sheet.summaries[item].topics = ids }
                    if let title = o.value("title") { sheet.summaries[item].title = title }
                }
            default: throw CLIError("Unsupported edit command")
            }
            // Apply after insertion/wrapping so the canonical setter sees the
            // final descendants and does not invent tasks on untracked groups.
            if let resultID, let progress = try requestedTaskProgress(o) {
                guard sheet.setTaskProgress(progress, for: resultID) else { throw CLIError("Task topic not found", code: .failure) }
            }
            book.sheets[index] = sheet
        }
        resultDetails["sheet"] = book.sheets[index].id.uuidString
        resultDetails["ok"] = true
        if let resultID { resultDetails["id"] = resultID.uuidString }
        return MutationResult(details: resultDetails, text: message)
    }

    /// Import only resource descriptors, retaining opaque destination payloads.
    private static func mergeResourceManifest(_ imported: Workbook, into target: inout Workbook) {
        guard case .object(let incoming)? = imported.manifest["file-entries"] else { return }
        let existing: [String: JSONValue]
        if let value = target.manifest["file-entries"] {
            guard case .object(let entries) = value else { return }
            existing = entries
        } else {
            existing = [:]
        }
        var merged = existing
        for path in imported.resources.keys where merged[path] == nil {
            if let entry = incoming[path] { merged[path] = entry }
        }
        if merged != existing { target.manifest["file-entries"] = .object(merged) }
    }

    private static func insertion(_ value: String?, count: Int) throws -> Int {
        guard let value else { return count }
        guard let index = Int(value), (0...count).contains(index) else { throw CLIError("--index must be between 0 and \(count)") }
        return index
    }
    private static func insert(_ topic: Topic, into sheet: inout Sheet, parent: UUID?, index: String?) throws {
        if let parent {
            guard let p = sheet.find(parent) else { throw CLIError("Parent topic not found") }
            let target = try insertion(index, count: p.children.count)
            _ = sheet.update(parent) { $0.children.insert(topic, at: target); $0.collapsed = false }
        } else {
            let target = try insertion(index, count: sheet.floating.count)
            sheet.floating.insert(topic, at: target)
        }
    }
    private static func findItem(_ selector: String, ids: [UUID]) throws -> Int {
        let matches = ids.indices.filter { ids[$0].uuidString.lowercased() == selector.lowercased() || (selector.count >= 6 && ids[$0].uuidString.lowercased().hasPrefix(selector.lowercased())) }
        guard matches.count == 1, let index = matches.first else { throw CLIError(matches.isEmpty ? "Unknown item: \(selector)" : "Ambiguous item: \(selector)") }
        return index
    }
    private static func topicIDs(_ raw: String, in sheet: Sheet) throws -> [UUID] {
        let values = try strings(raw).map { try resolve($0, in: sheet) }
        var seen: Set<UUID> = []
        let unique = values.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { throw CLIError("At least one topic is required") }
        return unique
    }
    private static func clearCopiedPositions(_ topic: inout Topic) {
        topic.position = nil
        for index in topic.children.indices { clearCopiedPositions(&topic.children[index]) }
    }
    private static func reidentifySheet(_ original: Sheet, title: String?) -> Sheet {
        var copy = original.duplicated()
        if let title { copy.title = title }
        return copy
    }
    private static func isNone(_ raw: String) -> Bool { ["none", "null", "inherit"].contains(raw.lowercased()) }
    private static func optional(_ raw: String) -> String? { isNone(raw) ? nil : raw }
    private static func boolean(_ raw: String, name: String) throws -> Bool {
        switch raw.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: throw CLIError("--\(name) must be true or false")
        }
    }
    private static func number(_ raw: String, name: String, minimum: Double = -1_000_000_000, maximum: Double = 1_000_000_000) throws -> Double {
        guard let value = Double(raw), value.isFinite, (minimum...maximum).contains(value) else { throw CLIError("--\(name) must be a finite number between \(minimum) and \(maximum)") }
        return value
    }
    private static func point(_ raw: String, name: String) throws -> CGPoint {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2 else { throw CLIError("--\(name) must have the form X,Y") }
        return CGPoint(x: try number(parts[0], name: name), y: try number(parts[1], name: name))
    }
    private static func coordinates(_ o: CLIOptions) throws -> CGPoint? {
        if let value = o.value("position") { return isNone(value) ? nil : try point(value, name: "position") }
        if let x = o.value("x"), let y = o.value("y") { return CGPoint(x: try number(x, name: "x"), y: try number(y, name: "y")) }
        if o.value("x") != nil || o.value("y") != nil { throw CLIError("--x and --y must be specified together") }
        return nil
    }
    private static func strings(_ raw: String) throws -> [String] {
        if isNone(raw) || raw.isEmpty { return [] }
        if raw.hasPrefix("[") { return try JSONDecoder().decode([String].self, from: Data(raw.utf8)) }
        return raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    private static func skeleton(_ raw: String) throws -> Skeleton {
        func normalize(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let target = normalize(raw)
        let aliases: [String: Skeleton] = [
            "mindmap": .mindmap, "mindmapclockwise": .clockwise, "mindmapcounterclockwise": .counterclockwise,
            "anticlockwise": .counterclockwise, "mindmapleft": .left, "mindmapright": .right,
            "logicchart": .logic, "logicchartright": .logic, "logicchartleft": .logicLeft,
            "orgchart": .organization, "organizationchart": .organization, "organizationdown": .organization,
            "organizationchartdown": .organization, "organizationchartup": .organizationUp,
            "treechart": .tree, "treechartright": .tree, "treechartleft": .treeLeft,
            "horizontal": .timelineHorizontal, "horizontaltimeline": .timelineHorizontal,
            "vertical": .timelineVertical, "verticaltimeline": .timelineVertical,
            "timelineup": .timelineHorizontalUp, "timelinedown": .timelineHorizontalDown,
            "fishbone": .fishboneRight, "fishboneleftheaded": .fishboneLeft, "fishbonerightheaded": .fishboneRight,
            "brace": .bracket, "bracemap": .bracket, "bracemapright": .bracket, "bracemapleft": .bracketLeft,
            "bracketright": .bracket, "matrixrow": .matrix, "matrixrows": .matrix,
            "matrixcolumns": .matrixColumn, "treetablehorizontal": .treeTable
        ]
        if let s = aliases[target] { return s }
        if let s = Skeleton.allCases.first(where: { normalize($0.rawValue) == target || normalize($0.title) == target }) { return s }
        throw CLIError("Unknown skeleton '\(raw)'. Choices: \(Skeleton.allCases.map(\.rawValue).joined(separator: ", "))")
    }
    private static func configureSheet(_ sheet: inout Sheet, _ o: CLIOptions) throws {
        if let value = o.value("title", "name") { sheet.title = value }
        if let value = o.value("root") { sheet.root.title = value }
        if let value = o.value("skeleton") { sheet.skeleton = try skeleton(value); sheet.root.skeleton = nil }
        if let value = o.value("theme") {
            guard let palette = ThemePalette.named(value) else {
                throw CLIError("Unknown theme '\(value)'. Run aexus-mind themes.")
            }
            sheet.applyTheme(palette)
        }
        if let value = o.value("background") { sheet.options.background = optional(value) }
        if let value = o.value("rainbow") { sheet.options.rainbow = try boolean(value, name: "rainbow") }
        if let value = o.value("auto-balance") { sheet.options.autoBalance = try boolean(value, name: "auto-balance") }
        if let value = o.value("free-position") { sheet.options.freePosition = try boolean(value, name: "free-position") }
        if let value = o.value("compact") { sheet.options.compact = try boolean(value, name: "compact") }
        if let value = o.value("numbering") { sheet.options.numbering = try boolean(value, name: "numbering") }
    }
    private static func styleChoice(_ raw: String, name: String, allowed: [String]) throws -> String? {
        if isNone(raw) { return nil }
        let key = raw.lowercased()
        guard allowed.contains(key) else { throw CLIError("--\(name) must be one of \(allowed.joined(separator: ", ")) or none") }
        return key
    }
    private static func optionalBool(_ raw: String, name: String) throws -> Bool? {
        isNone(raw) ? nil : try boolean(raw, name: name)
    }
    private static func decodeTaskInfo(_ raw: String) throws -> TaskInfo {
        let task = try JSONDecoder().decode(TaskInfo.self, from: Data(raw.utf8))
        guard (0...100).contains(task.progress) else { throw CLIError("--task progress must be an integer from 0 to 100") }
        return task
    }
    private static func requestedTaskProgress(_ o: CLIOptions) throws -> Int? {
        // Even when explicit task removal wins, malformed input must not be ignored.
        var progress: Int?
        if let raw = o.value("progress") {
            guard let parsed = Int(raw), (0...100).contains(parsed) else { throw CLIError("--progress must be an integer from 0 to 100") }
            progress = parsed
        }
        var payload: TaskInfo?
        if let raw = o.value("task") {
            if isNone(raw) { return nil }
            if raw.hasPrefix("{") { payload = try decodeTaskInfo(raw) }
            else if try !boolean(raw, name: "task") { return nil }
        }
        if let progress { return progress }
        return payload?.progress
    }
    /// Read encoded metadata once on replacement, without decoding a pixel buffer.
    private static func imageIntrinsicSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: CGFloat(height), height: CGFloat(width))
            : CGSize(width: CGFloat(width), height: CGFloat(height))
    }
    private static func configureTopic(_ topic: inout Topic, _ o: CLIOptions) throws {
        if let value = o.value("title", "text") { topic.title = value }
        if let value = o.value("skeleton") { topic.skeleton = isNone(value) ? nil : try skeleton(value) }
        if let value = o.value("notes", "note") { topic.notes = value }
        if let value = o.value("notes-file") { topic.notes = try String(contentsOf: localURL(value), encoding: .utf8) }
        if let value = o.value("labels", "label") { topic.labels = try strings(value) }
        if let value = o.value("markers", "marker") { topic.markers = try strings(value) }
        if let value = o.value("link", "href") { topic.link = optional(value) }
        if let value = o.value("image") {
            let replacement: Data? = isNone(value) ? nil : try Data(contentsOf: localURL(value))
            // An explicit removal also clears stale metadata when image is already nil.
            // Identical nonnil bytes preserve the user's current display dimensions.
            if replacement == nil || replacement != topic.image {
                let intrinsic = replacement.flatMap { imageIntrinsicSize($0) }
                topic.image = replacement
                topic.resetImageDisplaySize()
                topic.setImageIntrinsicSize(intrinsic)
            }
        }
        if let value = o.value("equation") { topic.equation = optional(value) }
        if let value = o.value("callout") { topic.callout = optional(value) }
        if let value = o.value("collapsed") { topic.collapsed = try boolean(value, name: "collapsed") }
        if o.value("position", "x", "y") != nil { topic.position = try coordinates(o) }
        if let value = o.value("shape") { topic.style.shape = value }
        if let value = o.value("fill") { topic.style.fill = optional(value) }
        if let value = o.value("border") { topic.style.border = optional(value) }
        if let value = o.value("text-color") { topic.style.textColor = optional(value) }
        if let value = o.value("font-size") { topic.style.fontSize = isNone(value) ? nil : try number(value, name: "font-size", minimum: 1, maximum: 512) }
        if let value = o.value("font-name") { topic.style.fontName = optional(value) }
        if let value = o.value("line-width") { topic.style.lineWidth = try number(value, name: "line-width", minimum: 0, maximum: 128) }
        if let value = o.value("line-style") { topic.style.lineStyle = value }
        if let value = o.value("tapered") { topic.style.tapered = try boolean(value, name: "tapered") }
        if let value = o.value("hand-drawn") { topic.style.handDrawn = try boolean(value, name: "hand-drawn") }
        if let value = o.value("fill-opacity") { topic.style.fillOpacity = isNone(value) ? nil : try number(value, name: "fill-opacity", minimum: 0, maximum: 1) }
        if let value = o.value("border-width") { topic.style.borderWidth = isNone(value) ? nil : try number(value, name: "border-width", minimum: 0, maximum: 12) }
        if let value = o.value("border-dash") { topic.style.borderDash = try styleChoice(value, name: "border-dash", allowed: ["solid", "dashed", "dotted"]) }
        if let value = o.value("bold") { topic.style.bold = try optionalBool(value, name: "bold") }
        if let value = o.value("italic") { topic.style.italic = try optionalBool(value, name: "italic") }
        if let value = o.value("underline") { topic.style.underline = try optionalBool(value, name: "underline") }
        if let value = o.value("strikethrough") { topic.style.strikethrough = try optionalBool(value, name: "strikethrough") }
        if let value = o.value("text-alignment") { topic.style.textAlignment = try styleChoice(value, name: "text-alignment", allowed: ["left", "center", "right"]) }
        // Progress alone is applied through Sheet.setTaskProgress after the
        // topic joins its final tree. Other task fields explicitly track it.
        let taskFields = ["task", "start", "due", "assignee"]
        if let raw = o.value("task"), isNone(raw) { topic.task = nil }
        else if taskFields.contains(where: { o.options[$0] != nil }) {
            var task = topic.task ?? TaskInfo()
            if let raw = o.value("task") {
                if raw.hasPrefix("{") { task = try decodeTaskInfo(raw) }
                else if try !boolean(raw, name: "task") { topic.task = nil; return }
            }
            if let raw = o.value("start") { task.start = optional(raw) }
            if let raw = o.value("due") { task.due = optional(raw) }
            if let raw = o.value("assignee") { task.assignee = raw }
            topic.task = task
        }
    }
    private static func verify(_ book: Workbook) throws {
        guard !book.sheets.isEmpty else { throw CLIError("Workbook must contain at least one sheet", code: .inputError) }
        var sheetIDs: Set<UUID> = []
        for sheet in book.sheets {
            guard sheetIDs.insert(sheet.id).inserted else { throw CLIError("Duplicate sheet UUID: \(sheet.id)", code: .inputError) }
            var topicIDs: Set<UUID> = []
            for topic in sheet.allTopics {
                guard topicIDs.insert(topic.id).inserted else { throw CLIError("Duplicate topic UUID: \(topic.id) in '\(sheet.title)'", code: .inputError) }
                if let position = topic.position, !position.x.isFinite || !position.y.isFinite { throw CLIError("Non-finite position on topic \(topic.id)", code: .inputError) }
                if let size = topic.style.fontSize, !size.isFinite || size <= 0 { throw CLIError("Invalid font size on topic \(topic.id)", code: .inputError) }
                if !topic.style.lineWidth.isFinite || topic.style.lineWidth < 0 { throw CLIError("Invalid line width on topic \(topic.id)", code: .inputError) }
                if let opacity = topic.style.fillOpacity, !opacity.isFinite || !(0...1).contains(opacity) { throw CLIError("Invalid fill opacity on topic \(topic.id)", code: .inputError) }
                if let width = topic.style.borderWidth, !width.isFinite || !(0...12).contains(width) { throw CLIError("Invalid border width on topic \(topic.id)", code: .inputError) }
                if let dash = topic.style.borderDash, !["solid", "dashed", "dotted"].contains(dash) { throw CLIError("Invalid border dash on topic \(topic.id)", code: .inputError) }
                if let alignment = topic.style.textAlignment, !["left", "center", "right"].contains(alignment) { throw CLIError("Invalid text alignment on topic \(topic.id)", code: .inputError) }
                if let task = topic.task, !(0...100).contains(task.progress) { throw CLIError("Invalid progress on topic \(topic.id)", code: .inputError) }
            }
            var relationshipIDs = Set<UUID>()
            for relationship in sheet.relationships {
                guard relationshipIDs.insert(relationship.id).inserted else { throw CLIError("Duplicate relationship UUID: \(relationship.id)", code: .inputError) }
                guard topicIDs.contains(relationship.source), topicIDs.contains(relationship.target) else { throw CLIError("Dangling relationship \(relationship.id) in '\(sheet.title)'", code: .inputError) }
                for point in [relationship.control1, relationship.control2].compactMap({ $0 }) {
                    guard point.x.isFinite, point.y.isFinite else { throw CLIError("Non-finite control point on relationship \(relationship.id)", code: .inputError) }
                }
            }
            var boundaryIDs = Set<UUID>()
            for boundary in sheet.boundaries {
                guard boundaryIDs.insert(boundary.id).inserted else { throw CLIError("Duplicate boundary UUID: \(boundary.id)", code: .inputError) }
                guard !boundary.topics.isEmpty, boundary.topics.allSatisfy(topicIDs.contains) else { throw CLIError("Dangling or empty boundary \(boundary.id) in '\(sheet.title)'", code: .inputError) }
            }
            var summaryIDs = Set<UUID>()
            for summary in sheet.summaries {
                guard summaryIDs.insert(summary.id).inserted else { throw CLIError("Duplicate summary UUID: \(summary.id)", code: .inputError) }
                guard !summary.topics.isEmpty, summary.topics.allSatisfy(topicIDs.contains) else { throw CLIError("Dangling or empty summary \(summary.id) in '\(sheet.title)'", code: .inputError) }
            }
        }
    }

    private static func renderCommand(_ writeOutput: (String) -> Void, _ o: CLIOptions) throws {
        try o.check(
            ["file", "input", "output", "format", "lang", "theme", "skeleton", "scale"],
            flags: ["transparent", "copy", "stdin", "force"]
        )
        try o.checkPositionals(maximum: 2)

        // 1. Validate positional arguments and read source code from stdin (`-` or `--stdin`) or file path
        let hasInputOption = o.value("input") != nil || o.value("file") != nil
        let hasOutputOption = o.value("output") != nil
        let explicitStdin = o.has("stdin")
        let rawInputArg = o.arg(0)
        let useStdin = explicitStdin || rawInputArg == "-"
        let positionalOutputArg: String?

        if explicitStdin {
            if hasInputOption {
                throw CLIError("Cannot combine --stdin with an input file")
            }
            if rawInputArg == "-" {
                if hasOutputOption {
                    try o.checkPositionals(maximum: 1)
                    positionalOutputArg = nil
                } else {
                    try o.checkPositionals(maximum: 2)
                    positionalOutputArg = o.arg(1)
                }
            } else if hasOutputOption {
                if !o.positional.isEmpty {
                    throw CLIError("Cannot combine --stdin with an input file")
                }
                positionalOutputArg = nil
            } else {
                if o.positional.count > 1 {
                    throw CLIError("Cannot combine --stdin with an input file")
                }
                positionalOutputArg = o.arg(0)
            }
        } else {
            // CLIOptions.init already inserts --input / --file into positional[0],
            // so positional[0] is the input source and positional[1] is the optional output path.
            if hasOutputOption {
                try o.checkPositionals(maximum: 1)
                positionalOutputArg = nil
            } else {
                try o.checkPositionals(maximum: 2)
                positionalOutputArg = o.arg(1)
            }
        }
        let sourceText: String
        let sourceExtension: String
        let fallbackTitle: String

        if useStdin {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else {
                throw CLIError("Standard input is not valid UTF-8 text", code: .inputError)
            }
            sourceText = text
            sourceExtension = ""
            fallbackTitle = "Mind Map"
        } else {
            let inputPath = try o.require("input", "file", at: 0)
            let sourceURL = localURL(inputPath)
            try requireInputFile(sourceURL)
            sourceText = try String(contentsOf: sourceURL, encoding: .utf8)
            sourceExtension = sourceURL.pathExtension.lowercased()
            let baseName = sourceURL.deletingPathExtension().lastPathComponent
            fallbackTitle = baseName.isEmpty ? "Mind Map" : baseName
        }

        // 2. Resolve language
        let explicitLanguage: MindCodeLanguage?
        if let rawLang = o.value("lang")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            switch rawLang {
            case "markdown", "md": explicitLanguage = .markdown
            case "mermaid", "mmd": explicitLanguage = .mermaid
            default: throw CLIError("Invalid --lang '\(rawLang)'. Expected 'markdown' or 'mermaid'.")
            }
        } else if sourceExtension == "mmd" || sourceExtension == "mermaid" {
            explicitLanguage = .mermaid
        } else {
            explicitLanguage = nil
        }

        // 3. Parse source into Workbook
        let baseSheet = Sheet(title: fallbackTitle, root: Topic(title: fallbackTitle))
        let parsed = MindCodeDSL.parse(sourceText, language: explicitLanguage, baseSheet: baseSheet)
        var sheets = parsed.sheets

        // 4. Apply CLI --theme and --skeleton overrides
        if let themeArg = o.value("theme") {
            guard let palette = MindCodeDSL.resolveTheme(themeArg) else {
                throw CLIError("Unknown theme '\(themeArg)'. Run aexus-mind themes.")
            }
            for i in sheets.indices {
                sheets[i].applyTheme(palette)
            }
        }
        if let skeletonArg = o.value("skeleton") {
            guard let sk = MindCodeDSL.resolveSkeleton(skeletonArg) else {
                throw CLIError("Unknown skeleton '\(skeletonArg)'. Run aexus-mind skeletons.")
            }
            for i in sheets.indices {
                sheets[i].skeleton = sk
                sheets[i].root.skeleton = nil
            }
        }

        let book = Workbook(sheets: sheets)
        try verify(book)

        // 5. Resolve output path and format
        let outputArg = o.value("output") ?? positionalOutputArg
        let destination: URL? = outputArg.map(localURL)
        if let destination { try checkStudyOutput(destination) }
        let copyToClipboard = o.has("copy")

        let rawFormat: String
        if let explicitFmt = o.value("format")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !explicitFmt.isEmpty {
            rawFormat = explicitFmt
        } else if let ext = destination?.pathExtension.lowercased(), !ext.isEmpty {
            rawFormat = ext
        } else if copyToClipboard {
            rawFormat = "png"
        } else {
            throw CLIError("Specify --output <path>, --copy, or --format <png|svg|pdf|jpg|xmind|md|mmd|json>.")
        }

        let canonicalFormat: String
        switch rawFormat {
        case "png": canonicalFormat = "png"
        case "svg": canonicalFormat = "svg"
        case "pdf": canonicalFormat = "pdf"
        case "jpg", "jpeg": canonicalFormat = "jpg"
        case "xmind": canonicalFormat = "xmind"
        case "md", "markdown": canonicalFormat = "md"
        case "mmd", "mermaid": canonicalFormat = "mmd"
        case "json": canonicalFormat = "json"
        default:
            throw CLIError("Unsupported render format '\(rawFormat)'. Expected png, svg, pdf, jpg, xmind, md, mmd, or json.")
        }

        guard destination != nil || copyToClipboard else {
            throw CLIError("Specify --output <path> and/or --copy.")
        }

        // Validate --copy format compatibility BEFORE writing any output file
        let copySupportedFormats: Set<String> = ["png", "svg", "md", "mmd", "json"]
        if copyToClipboard && !copySupportedFormats.contains(canonicalFormat) {
            throw CLIError("--copy supports png, svg, md, mmd, and json formats")
        }

        let defaultScale = (canonicalFormat == "svg" || canonicalFormat == "pdf") ? "1" : "2"
        let scale = try number(o.value("scale") ?? defaultScale, name: "scale", minimum: 0.25, maximum: 8)
        let transparent = o.has("transparent")

        // 6. Write output file if requested
        if let destination {
            if !o.has("force"), FileManager.default.fileExists(atPath: destination.path) {
                throw CLIError("File already exists: \(destination.path). Use --force to overwrite.", code: .ioError)
            }
            switch canonicalFormat {
            case "md":
                let text = MindCodeDSL.serialize(book, language: .markdown)
                try Data(text.utf8).write(to: destination, options: .atomic)
            case "mmd":
                let text = MindCodeDSL.serialize(book, language: .mermaid)
                try Data(text.utf8).write(to: destination, options: .atomic)
            default:
                try MindMapExport.write(book, format: canonicalFormat, to: destination, scale: scale, transparent: transparent)
            }
        }

        // 7. Copy to NSPasteboard.general if --copy is set
        if copyToClipboard {
            let pb = NSPasteboard.general
            pb.clearContents()
            switch canonicalFormat {
            case "png":
                let png = try MindMapExport.pngData(for: book, scale: scale, transparent: transparent)
                let item = NSPasteboardItem()
                item.setData(png, forType: .png)
                if let image = NSImage(data: png), let tiff = image.tiffRepresentation {
                    item.setData(tiff, forType: .tiff)
                }
                pb.writeObjects([item])
            case "svg":
                let svg = try MindMapExport.svgString(for: book, transparent: transparent)
                pb.setString(svg, forType: .string)
                pb.setData(Data(svg.utf8), forType: NSPasteboard.PasteboardType("public.svg-image"))
            case "md":
                let text = MindCodeDSL.serialize(book, language: .markdown)
                pb.setString(text, forType: .string)
            case "mmd":
                let text = MindCodeDSL.serialize(book, language: .mermaid)
                pb.setString(text, forType: .string)
            case "json":
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                let data = try encoder.encode(book)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw CLIError("Unable to encode JSON", code: .failure)
                }
                pb.setString(text, forType: .string)
            default:
                throw CLIError("--copy supports png, svg, md, mmd, and json formats")
            }
        }

        var payload: [String: Any] = [
            "ok": true,
            "format": canonicalFormat,
            "language": parsed.language.rawValue,
            "sheets": book.sheets.count,
            "topics": parsed.topicCount,
            "copied": copyToClipboard,
            "diagnostics": parsed.diagnostics.map { ["line": $0.line, "message": $0.message, "isError": $0.isError] as [String: Any] }
        ]
        if let destination { payload["file"] = destination.path }
        let summaryText = destination?.path ?? "Copied \(canonicalFormat.uppercased()) to clipboard (\(parsed.topicCount) topics)"
        try result(writeOutput, o, payload, text: summaryText)
    }
}
