import Foundation
import Darwin
import MarginCore

// MARK: - Output Formats & Global CLI Options

public enum MarginCLIFormat: String, CaseIterable, Sendable {
    case table
    case json
    case jsonl
    case yaml
    case quiet
}

public struct MarginCLIGlobals: Sendable {
    public var dbPath: String?
    public var sockPath: String?
    public var format: MarginCLIFormat
    public var formatExplicit: Bool
    public var prettyJSON: Bool
    public var useColor: Bool
    public var showHelp: Bool
    public var showVersion: Bool
    public var readStdin: Bool

    public var isStdoutTTY: Bool {
        isatty(STDOUT_FILENO) != 0
    }
}

public enum MarginCLIError: LocalizedError, CustomStringConvertible, Sendable {
    case usage(String)
    case notFound(String)
    case invalidInput(String)
    case ipcUnavailable(String)
    case executionFailed(String)

    public var description: String {
        switch self {
        case .usage(let msg): return msg
        case .notFound(let msg): return msg
        case .invalidInput(let msg): return msg
        case .ipcUnavailable(let msg): return msg
        case .executionFailed(let msg): return msg
        }
    }

    public var errorDescription: String? { description }

    public var exitCode: Int32 {
        switch self {
        case .usage: return 2
        case .notFound: return 3
        case .invalidInput: return 4
        case .ipcUnavailable: return 5
        case .executionFailed: return 1
        }
    }
}

private enum MarginCLIBoolean {
    static func parse(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes", "on": return true
        case "false", "0", "no", "off": return false
        default: return nil
        }
    }

    static func value(for key: String, flags: [String: [String]], boolFlags: Set<String>) -> Bool? {
        if let raw = flags[key]?.last, let value = parse(raw) { return value }
        if boolFlags.contains(key) { return true }
        guard key != "color" else { return nil }
        let negatedKey = "no-\(key)"
        if let raw = flags[negatedKey]?.last, let value = parse(raw) { return !value }
        if boolFlags.contains(negatedKey) { return false }
        return nil
    }
}

// MARK: - Parsed Command & Stdin / Pipe Helpers

public struct MarginCLIParsedCommand: Sendable {
    public let globals: MarginCLIGlobals
    public let positionals: [String]
    public let flags: [String: [String]]
    public let boolFlags: Set<String>
    public let env: [String: String]

    public init(
        globals: MarginCLIGlobals,
        positionals: [String],
        flags: [String: [String]],
        boolFlags: Set<String>,
        env: [String: String]
    ) {
        self.globals = globals
        self.positionals = positionals
        self.flags = flags
        self.boolFlags = boolFlags
        self.env = env
    }

    public static func normalizeKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("-") { s.removeFirst() }
        return s.lowercased()
    }

    public func flag(_ names: String...) -> String? {
        for name in names {
            let key = Self.normalizeKey(name)
            if let values = flags[key], let last = values.last {
                return last
            }
        }
        return nil
    }

    /// Presence of a value-taking option, including zero, "false", or a missing argument.
    public func containsOption(_ names: String...) -> Bool {
        names.contains { name in
            let key = Self.normalizeKey(name)
            return flags[key] != nil || boolFlags.contains(key)
        }
    }

    public func allFlags(_ names: String...) -> [String] {
        var out: [String] = []
        for name in names {
            let key = Self.normalizeKey(name)
            if let values = flags[key] {
                out.append(contentsOf: values)
            }
        }
        return out
    }

    public func csvFlags(_ names: String...) -> [String] {
        var out: [String] = []
        for name in names {
            let key = Self.normalizeKey(name)
            if let values = flags[key] {
                for raw in values {
                    let parts = raw.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    out.append(contentsOf: parts)
                }
            }
        }
        return out
    }

    public func hasFlag(_ names: String...) -> Bool {
        for name in names {
            let key = Self.normalizeKey(name)
            if let value = MarginCLIBoolean.value(for: key, flags: flags, boolFlags: boolFlags) {
                return value
            }
            if flags[key]?.last != nil { return true }
        }
        return false
    }

    public func boolValue(_ names: String...) -> Bool? {
        for name in names {
            let key = Self.normalizeKey(name)
            if let value = MarginCLIBoolean.value(for: key, flags: flags, boolFlags: boolFlags) {
                return value
            }
        }
        return nil
    }

    public func intFlag(_ names: String..., default defaultValue: Int? = nil) -> Int? {
        for name in names {
            if let raw = flag(name), let v = Int(raw.trimmingCharacters(in: .whitespaces)) {
                return v
            }
        }
        return defaultValue
    }

    public func doubleFlag(_ names: String..., default defaultValue: Double? = nil) -> Double? {
        for name in names {
            if let raw = flag(name), let v = Double(raw.trimmingCharacters(in: .whitespaces)) {
                return v
            }
        }
        return defaultValue
    }

    public func rectFlag(_ names: String...) throws -> (Double, Double, Double, Double)? {
        try parsedRectFlag(names)
    }

    /// Explicit normalized flags override automatic detection for unit-sized coordinates.
    public func codableRectFlag(_ names: String...) throws -> CodableRect? {
        guard let rect = try parsedRectFlag(names) else { return nil }
        let (x, y, w, h) = rect
        let inferred = x >= 0.0 && y >= 0.0 && x <= 1.0 && y <= 1.0
            && w > 0.0 && w <= 1.0 && h > 0.0 && h <= 1.0
        return CodableRect(
            x: x, y: y, width: w, height: h,
            isNormalized: boolValue("normalized") ?? inferred
        )
    }

    private func parsedRectFlag(_ names: [String]) throws -> (Double, Double, Double, Double)? {
        // A valued alias keeps precedence over another alias supplied without a value.
        for name in names {
            if let raw = flag(name) { return try Self.parseRect(raw) }
        }
        for name in names {
            let key = Self.normalizeKey(name)
            if boolFlags.contains(key) {
                throw MarginCLIError.invalidInput(
                    "Missing value for --\(key). Expected 'x,y,w,h' (4 finite comma-separated numbers)."
                )
            }
        }
        return nil
    }

    private static func parseRect(_ raw: String) throws -> (Double, Double, Double, Double) {
        let fields = raw.split(separator: ",", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard fields.count == 4, numbers.count == 4, numbers.allSatisfy({ $0.isFinite }) else {
            throw MarginCLIError.invalidInput("Invalid rect '\(raw)'. Expected 'x,y,w,h' (4 finite comma-separated numbers).")
        }
        return (numbers[0], numbers[1], numbers[2], numbers[3])
    }

    public func positional(_ index: Int) -> String? {
        guard index >= 0 && index < positionals.count else { return nil }
        return positionals[index]
    }

    public func requireID(
        at positionalIndex: Int? = nil,
        flags flagNames: [String] = ["id"],
        label: String = "id",
        allowStdinPipe: Bool = true
    ) throws -> String {
        if let idx = positionalIndex, let pos = positional(idx), !pos.isEmpty {
            return pos
        }
        for fn in flagNames {
            if let val = flag(fn), !val.isEmpty {
                return val
            }
        }
        if allowStdinPipe && (globals.readStdin || isatty(STDIN_FILENO) == 0) {
            if let piped = MarginCLIStdin.readAvailableText()?.trimmingCharacters(in: .whitespacesAndNewlines), !piped.isEmpty {
                if let extracted = try MarginCLIStdin.singleID(from: piped, preferredKeys: flagNames + ["id"]) {
                    return extracted
                }
            }
        }
        let flagHint = flagNames.first.map { "--\($0)" } ?? "<id>"
        throw MarginCLIError.usage("Missing required \(label) (pass positional <\(label)> or \(flagHint)).")
    }

    public func resolveText(
        inlineFlags: [String] = ["text", "content", "body", "comment"],
        fileFlags: [String] = ["file", "text-file"],
        allowPipedStdin: Bool = false
    ) throws -> String? {
        for f in inlineFlags {
            if let val = flag(f) { return val }
        }
        for f in fileFlags {
            if let raw = flag(f) {
                let expanded = MarginCLIPaths.expand(raw)
                return try String(contentsOfFile: expanded, encoding: .utf8)
            }
        }
        if globals.readStdin || hasFlag("stdin") {
            return MarginCLIStdin.readAllText()
        }
        if allowPipedStdin && isatty(STDIN_FILENO) == 0 {
            return MarginCLIStdin.readAvailableText()
        }
        return nil
    }
}

public enum MarginCLIPaths {
    public static func expand(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("~") {
            return (trimmed as NSString).expandingTildeInPath
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL.path
        }
        let cwd = FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: cwd).appendingPathComponent(trimmed).standardizedFileURL.path
    }

    public static func defaultDatabasePath(env: [String: String]) -> String {
        if let custom = env["AEXUS_MARGIN_DB"], !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return expand(custom)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/AexusMarginReader/margin.sqlite"
    }

    public static func defaultSocketPath(env: [String: String]) -> String {
        if let custom = env["AEXUS_MARGIN_SOCK"], !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return expand(custom)
        }
        return "/tmp/aexus-margin.sock"
    }

    public static func defaultMediaDirectory(forDatabasePath dbPath: String) -> URL {
        let dbURL = URL(fileURLWithPath: dbPath)
        let dir = dbURL.deletingLastPathComponent().appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

public enum MarginCLIStdin {
    public static func readAllText() -> String? {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func readAvailableText() -> String? {
        var st = Darwin.stat()
        let timeoutMs: Int32
        if Darwin.fstat(STDIN_FILENO, &st) == 0 {
            let fmt = st.st_mode & S_IFMT
            if fmt == S_IFREG {
                return readAllText()
            }
            // Real anonymous/named Unix pipe (cmd1 | cmd2): wait up to 15s for upstream producer (e.g. OCR/import)
            timeoutMs = (fmt == S_IFIFO) ? 15_000 : 25
        } else {
            timeoutMs = 25
        }
        var pollfd = Darwin.pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        let ready: Int32 = {
            while true {
                let rc = Darwin.poll(&pollfd, 1, timeoutMs)
                if rc < 0 && errno == EINTR { continue }
                return rc
            }
        }()
        guard ready > 0 && (pollfd.revents & Int16(POLLIN | POLLHUP)) != 0 else {
            return nil
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func extractID(from raw: String, preferredKeys: [String]) -> String? {
        try? singleID(from: raw, preferredKeys: preferredKeys)
    }

    fileprivate static func singleID(from raw: String, preferredKeys: [String]) throws -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let isStructured = trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.hasPrefix("\"")
        if isStructured {
            if let value = decodeJSON(trimmed) {
                guard let id = try identifier(in: value, preferredKeys: preferredKeys) else {
                    throw MarginCLIError.invalidInput("Standard input JSON does not contain a non-empty ID under: \(preferredKeys.joined(separator: ", ")).")
                }
                return id
            }
            if lines.count > 1, lines.allSatisfy({ decodeJSON($0) != nil }) {
                throw multipleIDsError
            }
            throw MarginCLIError.invalidInput("Invalid JSON on standard input. Pass one object, a one-element array, or one JSONL record containing an ID.")
        }
        guard lines.count == 1 else { throw multipleIDsError }
        return lines.first
    }

    private static var multipleIDsError: MarginCLIError {
        .invalidInput("Standard input contains multiple records. This command accepts one ID; select one record or invoke the command once per ID.")
    }

    private static func decodeJSON(_ raw: String) -> Any? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private static let outputIDFieldAliases: [String: String] = [
        "doc": "documentID",
        "excerpt": "excerptID",
        "node": "targetNode",
        "studyset": "studySet"
    ]

    private static func identifier(in value: Any, preferredKeys: [String]) throws -> String? {
        if let object = value as? [String: Any] {
            for key in preferredKeys {
                let candidate = object[key] ?? outputIDFieldAliases[key].flatMap { object[$0] }
                if let candidate, let id = try identifier(in: candidate, preferredKeys: ["id"]) {
                    return id
                }
            }
            if let data = object["data"] { return try identifier(in: data, preferredKeys: preferredKeys) }
            return nil
        }
        if let records = value as? [Any] {
            guard records.count <= 1 else { throw multipleIDsError }
            guard let record = records.first else { return nil }
            return try identifier(in: record, preferredKeys: preferredKeys)
        }
        if let rawID = value as? String {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : id
        }
        return nil
    }
}

// MARK: - Argument Parser

public enum MarginCLIParser {
    private static let booleanOnlyFlags: Set<String> = [
        "cli", "headless", "json", "jsonl", "yaml", "table", "quiet", "pretty", "compact",
        "no-color", "ansi", "force-color", "help", "version", "stdin",
        "ocr", "permanent", "trash", "tree", "auto-node", "create-excerpt",
        "keep-sources", "apply-positions", "cascade", "bidirectional", "root", "recursive",
        "from-cloze", "from-nodes", "split-cloze", "pulse", "force", "all", "normalized", "empty-map",
        "import-to-mindmap", "import-map", "margin-column", "include-docs", "include-history",
        "include-scheduling-progress", "include-review-history", "include-media-images",
        "demo", "seed-demo", "with-annotations", "has-cloze", "has-comment", "auto-ocr",
        "only-cloze", "only-comments", "has-comments", "ocr-only", "run-ocr",
        "regenerate", "clear", "asc", "desc", "pinned", "open", "keep-nodes",
        "all-scenes", "all-themes", "motion", "persisted", "due-only", "starred-only", "starred", "queue-sidebar", "names", "single-line", "multi-select"
    ]

    private static let shortAliases: [String: String] = [
        "j": "json",
        "q": "quiet",
        "h": "help",
        "v": "version",
        "o": "out",
        "f": "file",
        "t": "title",
        "c": "color",
        "p": "page",
        "s": "studyset",
        "d": "doc",
        "n": "limit"
    ]

    public static func parse(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> MarginCLIParsedCommand {
        var positionals: [String] = []
        var flags: [String: [String]] = [:]
        var boolFlags: Set<String> = []
        var passthrough = false
        var idx = 0

        func isBooleanOption(_ key: String) -> Bool {
            // --root moves a category/node to the top level, but selects a
            // particular branch when exporting or reading a tree.
            if key == "root", let group = positionals.first?.lowercased() {
                if ["export", "outline", "outlines", "review", "deck", "decks"].contains(group) { return false }
                if ["mindmap", "map", "node", "nodes", "card"].contains(group),
                   ["tree", "hierarchy"].contains(positionals.dropFirst().first?.lowercased() ?? "tree") { return false }
            }
            return booleanOnlyFlags.contains(key) || key.hasPrefix("no-")
        }

        func recordOption(_ key: String, value: String? = nil) throws {
            if let value {
                if isBooleanOption(key), MarginCLIBoolean.parse(value) == nil {
                    throw MarginCLIError.usage("Invalid boolean value '\(value)' for --\(key). Use true or false.")
                }
                flags[key, default: []].append(value)
                boolFlags.remove(key)
            } else {
                flags.removeValue(forKey: key)
                boolFlags.insert(key)
            }
            // no-color is independent of the annotation --color value.
            let positiveKey = key.hasPrefix("no-") ? String(key.dropFirst(3)) : key
            if positiveKey != "color" {
                let oppositeKey = key == positiveKey ? "no-\(key)" : positiveKey
                flags.removeValue(forKey: oppositeKey)
                boolFlags.remove(oppositeKey)
            }
        }

        func consumeOption(_ key: String) throws {
            let next = idx + 1 < arguments.count ? arguments[idx + 1] : nil
            if let next, isBooleanOption(key) ? MarginCLIBoolean.parse(next) != nil : !isLikelyFlag(next) {
                try recordOption(key, value: next)
                idx += 2
            } else {
                try recordOption(key)
                idx += 1
            }
        }

        while idx < arguments.count {
            let arg = arguments[idx]
            if passthrough {
                positionals.append(arg)
                idx += 1
                continue
            }
            if arg == "--" {
                passthrough = true
                idx += 1
                continue
            }
            if arg.hasPrefix("--") && arg.count > 2 {
                let body = String(arg.dropFirst(2))
                if let eq = body.firstIndex(of: "=") {
                    try recordOption(String(body[..<eq]).lowercased(), value: String(body[body.index(after: eq)...]))
                    idx += 1
                } else {
                    try consumeOption(body.lowercased())
                }
                continue
            }
            if arg.hasPrefix("-") && arg != "-" && arg.count > 1 {
                if !isLikelyFlag(arg) {
                    positionals.append(arg)
                    idx += 1
                    continue
                }
                let shortBody = String(arg.dropFirst())
                if shortBody.count == 1 {
                    try consumeOption(shortAliases[shortBody] ?? shortBody.lowercased())
                } else if let eq = shortBody.firstIndex(of: "=") {
                    let rawShort = String(shortBody[..<eq])
                    try recordOption(
                        shortAliases[rawShort] ?? rawShort.lowercased(),
                        value: String(shortBody[shortBody.index(after: eq)...])
                    )
                    idx += 1
                } else {
                    for ch in shortBody {
                        try recordOption(shortAliases[String(ch)] ?? String(ch).lowercased())
                    }
                    idx += 1
                }
                continue
            }
            positionals.append(arg)
            idx += 1
        }

        func booleanValue(_ key: String) -> Bool? {
            MarginCLIBoolean.value(for: key, flags: flags, boolFlags: boolFlags)
        }
        func isEnabled(_ key: String) -> Bool { booleanValue(key) ?? false }

        let isTTY = isatty(STDOUT_FILENO) != 0
        let noColorEnv = env["NO_COLOR"] != nil || env["TERM"] == "dumb"
        let useColor: Bool = {
            if isEnabled("no-color") { return false }
            if isEnabled("ansi") || isEnabled("force-color") { return true }
            return isTTY && !noColorEnv
        }()

        var format: MarginCLIFormat = .table
        var formatExplicit = false
        if let rawFmt = flags["format"]?.last?.lowercased(), let parsedFmt = MarginCLIFormat(rawValue: rawFmt) {
            format = parsedFmt
            formatExplicit = true
        } else if let selected = [MarginCLIFormat.json, .jsonl, .yaml, .quiet, .table]
            .first(where: { isEnabled($0.rawValue) }) {
            format = selected
            formatExplicit = true
        }

        let databaseOption = flags["db"]?.last ?? flags["database"]?.last
        var socketOption = flags["sock"]?.last ?? flags["socket"]?.last
        if socketOption == nil, env["AEXUS_MARGIN_SOCK"]?.isEmpty != false,
           let library = databaseOption ?? env["AEXUS_MARGIN_DB"], !library.isEmpty,
           let session = try? MarginLibraryInstanceLaunch(databaseURL: URL(fileURLWithPath: MarginCLIPaths.expand(library))),
           let endpoint = session.environment["AEXUS_MARGIN_SOCK"], FileManager.default.fileExists(atPath: endpoint) {
            socketOption = endpoint
        }
        let globals = MarginCLIGlobals(
            dbPath: databaseOption,
            sockPath: socketOption,
            format: format,
            formatExplicit: formatExplicit,
            prettyJSON: isEnabled("compact") ? false : (booleanValue("pretty") ?? isTTY),
            useColor: useColor,
            showHelp: isEnabled("help"),
            showVersion: isEnabled("version"),
            readStdin: isEnabled("stdin")
        )

        return MarginCLIParsedCommand(
            globals: globals,
            positionals: positionals,
            flags: flags,
            boolFlags: boolFlags,
            env: env
        )
    }

    private static func isLikelyFlag(_ token: String) -> Bool {
        guard token.hasPrefix("-") && token.count > 1 else { return false }
        if Double(token) != nil { return false }
        if let comma = token.firstIndex(of: ","),
           Double(token[..<comma].trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
            return false
        }
        return true
    }
}
