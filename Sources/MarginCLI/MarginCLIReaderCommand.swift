import Foundation
import MarginCore

/// Reader controls share the exact typed preferences used by the native workspace.
/// Ephemeral navigation always needs a live acknowledgement; persisted preferences
/// remain useful when the GUI is closed and are explicitly labelled as such.
public enum MarginCLIReaderCommand {
    public static let uiAliases: [String: String] = [
        "reader-status": "status", "reader-settings": "settings",
        "reader-mode": "mode", "reading-mode": "mode",
        "reader-progress": "progress", "reader-immersive": "immersive",
        "reader-annotations": "annotations", "reader-brightness": "brightness",
        "reader-zoom": "zoom", "reader-tool": "tool",
        "reader-sidebar": "sidebar", "reader-inspector": "inspector",
        "reader-page": "page", "reader-seek": "seek", "reader-history": "history",
        "reader-link-mode": "link-mode", "reader-research": "research",
        "reader-library": "library", "reader-tabs-visible": "tabs",
        "reader-browser": "browser",
        "reader-epub-font": "epub-font", "reader-epub-font-size": "epub-font-size",
        "reader-epub-line-spacing": "epub-line-spacing", "reader-epub-paragraph-spacing": "epub-paragraph-spacing",
        "reader-epub-margin": "epub-margin", "reader-epub-justified": "epub-justified"
    ]

    private static let preferenceKeys: [String: String] = [
        "mode": "reader.display-mode", "tool": "reader.tool-mode",
        "zoom": "reader.zoom", "progress": "reader.shows-progress",
        "immersive": "reader.immersive", "annotations": "reader.shows-annotations",
        "brightness": "reader.brightness", "inspector": "reader.inspector-visible",
        "link-mode": "study.link-mode", "library": "reader.library-visible",
        "tabs": "reader.shows-tabs",
        "epub-font": "reader.epub-font", "epub-font-size": "reader.epub-font-size",
        "epub-line-spacing": "reader.epub-line-spacing", "epub-paragraph-spacing": "reader.epub-paragraph-spacing",
        "epub-margin": "reader.epub-margin", "epub-justified": "reader.epub-justified"
    ]

    public static func runUIAlias(
        cmd: MarginCLIParsedCommand, db: MarginDatabase,
        socketPath: String, fmt: MarginCLIFormatter
    ) throws {
        guard let alias = cmd.positional(1)?.lowercased(), let operation = uiAliases[alias] else {
            throw MarginCLIError.usage("Unknown reader UI command. Use 'aexus-margin help reader'.")
        }
        let forwarded = MarginCLIParsedCommand(
            globals: cmd.globals,
            positionals: ["reader", operation] + Array(cmd.positionals.dropFirst(2)),
            flags: cmd.flags, boolFlags: cmd.boolFlags, env: cmd.env
        )
        try run(cmd: forwarded, db: db, socketPath: socketPath, fmt: fmt, requireLive: true)
    }

    public static func run(
        cmd: MarginCLIParsedCommand, db: MarginDatabase,
        socketPath: String, fmt: MarginCLIFormatter, requireLive: Bool = false
    ) throws {
        do {
            try runValidated(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt, requireLive: requireLive)
        } catch let error as MarginPreferenceError {
            switch error {
            case .unknownKey: throw MarginCLIError.notFound(error.localizedDescription)
            case .invalidValue: throw MarginCLIError.invalidInput(error.localizedDescription)
            case .persistenceFailed: throw MarginCLIError.executionFailed(error.localizedDescription)
            }
        }
    }

    private static func runValidated(
        cmd: MarginCLIParsedCommand, db: MarginDatabase,
        socketPath: String, fmt: MarginCLIFormatter, requireLive: Bool
    ) throws {
        let operation = canonicalOperation(cmd.positional(1) ?? "status")
        if operation == "browser" {
            try MarginCLIResearchBrowserCommand.run(cmd: cmd, socketPath: socketPath, fmt: fmt)
            return
        }
        if operation == "viewport" || operation == "inspect" {
            try MarginCLILiveAppCommand.runViewport(socketPath: socketPath, fmt: fmt)
            return
        }
        if operation == "scroll" {
            try MarginCLILiveAppCommand.runScroll(cmd: cmd, socketPath: socketPath, fmt: fmt)
            return
        }
        if operation == "tabs-reorder" || operation == "tab-reorder" {
            let docToken = try cmd.requireID(at: 2, flags: ["doc", "document", "id"], label: "doc-id")
            guard let doc = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: docToken, in: db), !doc.isTrashed else {
                throw MarginCLIError.notFound("Document '\(docToken)' not found.")
            }
            var args: [String: String] = [:]
            if let beforeTok = cmd.flag("before") {
                guard let target = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: beforeTok, in: db) else {
                    throw MarginCLIError.notFound("Target document '\(beforeTok)' not found.")
                }
                args["before"] = target.id
            } else if let afterTok = cmd.flag("after") {
                guard let target = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: afterTok, in: db) else {
                    throw MarginCLIError.notFound("Target document '\(afterTok)' not found.")
                }
                args["after"] = target.id
            } else if let idxStr = cmd.flag("index") ?? cmd.positional(3), let idx = Int(idxStr), idx >= 0 {
                args["index"] = String(idx)
            } else {
                throw MarginCLIError.usage("Usage: aexus-margin reader tabs-reorder <doc-id> [--before <id> | --after <id> | --index <n>]")
            }
            guard let resp = MarginCLILiveAppCommand.sendLiveCommand("tab-reorder", args: args, documentID: doc.id, socketPath: socketPath) else {
                throw unavailable(socketPath)
            }
            try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
            return
        }
        if operation == "crop" || operation == "smart-crop" {
            let docID: String
            if let explicit = cmd.flag("doc", "document", "id") {
                guard let d = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: explicit, in: db), !d.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(explicit)' not found.")
                }
                docID = d.id
            } else if let live = MarginIPCClient.send(IPCRequest(action: .status), socketPath: socketPath),
                      live.ok, let activeID = live.activeDocumentID {
                docID = activeID
            } else {
                throw MarginCLIError.usage("Usage: aexus-margin reader crop [on|off|toggle] [--doc <doc-id>]")
            }
            let rawVal = (cmd.positional(2) ?? cmd.flag("value") ?? "toggle").lowercased()
            let explicitBool: Bool?
            switch rawVal {
            case "on", "true", "1", "yes", "enable": explicitBool = true
            case "off", "false", "0", "no", "disable": explicitBool = false
            case "toggle": explicitBool = nil
            default: throw MarginCLIError.invalidInput("Invalid crop value '\(rawVal)'; expected on | off | toggle.")
            }
            let updatedDoc = try db.inTransaction { () throws -> MarginDocument in
                guard let cur = db.getDocument(id: docID), !cur.isTrashed,
                      let saved = try db.updateDocumentSmartCrop(documentID: cur.id, enabled: explicitBool ?? !cur.smartCropEnabled) else {
                    throw MarginCLIError.notFound("Document '\(docID)' not found.")
                }
                return saved
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                updatedDoc,
                quietId: updatedDoc.id,
                title: "Updated Reader SmartCrop",
                fields: [("Document ID", updatedDoc.id), ("SmartCrop", updatedDoc.smartCropEnabled ? "ON" : "OFF")]
            )
            return
        }
        try validateOptions(cmd)
        let persistedOnly = cmd.boolValue("persisted") ?? false
        guard !(persistedOnly && requireLive) else {
            throw MarginCLIError.usage("UI reader controls require a live workspace. Use 'reader ... --persisted' to edit saved preferences explicitly.")
        }
        guard !cmd.globals.readStdin else {
            throw MarginCLIError.usage("Reader controls do not consume standard input. Use settings set <key> --stdin for preference input.")
        }
        guard cmd.positionals.count <= 3 else {
            throw MarginCLIError.usage("Usage: reader <command> [value] [--persisted]. Use 'aexus-margin help reader'.")
        }
        let positional = cmd.positional(2)
        let flagged = cmd.flag("value")
        guard positional == nil || flagged == nil else {
            throw MarginCLIError.usage("Provide one reader value, either positional or --value.")
        }
        let suppliedValue = positional ?? flagged

        if operation == "settings" {
            guard suppliedValue == nil else {
                throw MarginCLIError.usage("Usage: reader settings [--json]. Use settings set <key> <value> to edit one preference.")
            }
            if requireLive {
                try sendLive(operation: "status", value: nil, socketPath: socketPath, fmt: fmt)
            } else {
                try emitPreferences(try readerPreferences(in: db), command: operation,
                                    message: "Saved reader preferences; live UI state is not inferred.", fmt: fmt)
            }
            return
        }

        if operation == "status" {
            guard suppliedValue == nil else { throw MarginCLIError.usage("Usage: reader status [--persisted] [--json]") }
            if !persistedOnly, let response = send(operation: "status", value: nil, socketPath: socketPath) {
                try emitLive(response, socketPath: socketPath, fmt: fmt)
            } else if requireLive {
                throw unavailable(socketPath)
            } else {
                try emitPreferences(try readerPreferences(in: db), command: operation,
                                    message: persistedOnly
                                        ? "Saved preferences only; no live workspace was queried."
                                        : "GUI offline; reporting saved preferences. Current document, page, and navigation history are unknown.",
                                    fmt: fmt)
            }
            return
        }

        guard operation == "sidebar" || operation == "page" || operation == "seek" || operation == "history" || operation == "research" || preferenceKeys[operation] != nil else {
            throw MarginCLIError.usage("Unknown reader command '\(operation)'. Use 'aexus-margin help reader'.")
        }
        guard let rawValue = suppliedValue, !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("reader \(operation) requires a value. Use 'aexus-margin help reader'.")
        }
        let value = try canonicalValue(rawValue, operation: operation)
        let isNavigation = operation == "page" || operation == "seek" || operation == "history" || operation == "research"
        if isNavigation {
            guard !persistedOnly else {
                throw MarginCLIError.usage("Page, history, and research requests are live operations and cannot be performed with --persisted.")
            }
            try sendLive(operation: operation, value: value, socketPath: socketPath, fmt: fmt)
            return
        }

        // Validate all scalar values before contacting or mutating either owner.
        if let key = preferenceKeys[operation], value != "toggle" {
            _ = try MarginPreferenceCatalog.definition(for: key).parse(value)
        }
        if !persistedOnly {
            if let response = send(operation: operation, value: value, socketPath: socketPath) {
                try emitLive(response, socketPath: socketPath, fmt: fmt)
                return
            }
            // A missing reply can follow a successful live mutation. Replaying a
            // toggle against the saved result would invert it a second time.
            if value == "toggle" {
                throw MarginCLIError.ipcUnavailable("Reader toggle acknowledgement was not received; its outcome is unconfirmed and it was not retried. Query reader status, or use --persisted for an explicit offline toggle.")
            }
        }
        if requireLive { throw unavailable(socketPath) }

        // Capture one baseline before resolving toggles; CAS then protects the
        // exact version whose boolean value is being inverted.
        let expected = Dictionary(uniqueKeysWithValues: try readerPreferences(in: db).map { ($0.key, $0) })
        var values: [String: MarginPreferenceValue] = [:]
        if operation == "sidebar" {
            if let tab = ReaderDrawerTab.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame }) {
                values["reader.navigator-tab"] = .string(tab.rawValue)
                values["reader.navigator-visible"] = .boolean(true)
            } else {
                values["reader.navigator-visible"] = try booleanValue(value, key: "reader.navigator-visible", expected: expected)
            }
        } else if let key = preferenceKeys[operation] {
            if value == "toggle" { values[key] = try booleanValue(value, key: key, expected: expected) }
            else { values[key] = try MarginPreferenceCatalog.definition(for: key).parse(value) }
        }
        let result = try MarginPreferenceCatalog.persistPreferenceChanges(values, expected: expected, in: db)
        guard result.conflictedKeys.isEmpty else {
            throw MarginCLIError.executionFailed("Reader preference changed concurrently; retry: \(result.conflictedKeys.sorted().joined(separator: ", ")).")
        }
        try emitPreferences(result.records, command: operation,
                            message: "Reader preference saved. This response does not confirm a visible GUI change.", fmt: fmt)
    }

    private static func canonicalOperation(_ raw: String) -> String {
        switch raw.lowercased() {
        case "display-mode", "display", "reading-mode": return "mode"
        case "show-progress", "scrollbar": return "progress"
        case "immersion": return "immersive"
        case "show-annotations": return "annotations"
        case "navigator", "drawer": return "sidebar"
        case "right-sidebar", "right-drawer": return "inspector"
        case "goto": return "page"
        case "navigate": return "history"
        case "linkage": return "link-mode"
        case "prefs", "preferences": return "settings"
        default: return raw.lowercased()
        }
    }

    private static func canonicalValue(_ raw: String, operation: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        switch operation {
        case "mode":
            switch lower {
            case "vertical", "scroll", "continuous": return ReaderDisplayMode.continuous.rawValue
            case "horizontal", "paged", "page", "single", "single-page", "singlepage": return ReaderDisplayMode.singlePage.rawValue
            case "double", "double-page", "spread", "two-up", "two-page", "twopage": return ReaderDisplayMode.twoPage.rawValue
            default: throw MarginCLIError.invalidInput("Invalid reading mode '\(raw)'; expected continuous/vertical, singlePage/horizontal, or twoPage.")
            }
        case "tool":
            let aliases = ["select": "selectText", "text": "selectText", "extend-note": "extendNote", "rect": "rectExcerpt", "lasso": "lassoExcerpt",
                           "ocr": "ocrBox", "rectangle": "shapeRect", "arrow": "shapeArrow", "pan": "hand"]
            let candidate = aliases[lower] ?? text
            guard let tool = ReaderToolMode.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(candidate) == .orderedSame }) else {
                throw MarginCLIError.invalidInput("Invalid reader tool '\(raw)'; expected \(ReaderToolMode.allCases.map(\.rawValue).joined(separator: " | ")).")
            }
            return tool.rawValue
        case "progress", "immersive", "annotations", "inspector", "library", "tabs", "epub-justified":
            return try booleanString(text)
        case "sidebar":
            if let tab = ReaderDrawerTab.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(text) == .orderedSame }) {
                return tab.rawValue
            }
            return try booleanString(text)
        case "zoom", "brightness":
            if operation == "zoom" && lower == "reset" { return "1.0" }
            let isPercentage = text.hasSuffix("%")
            let numericText = isPercentage ? String(text.dropLast()) : text
            guard let number = Double(numericText), number.isFinite else {
                throw MarginCLIError.invalidInput("Invalid \(operation) '\(raw)'; expected a finite numeric scale or percentage.")
            }
            return String(isPercentage ? number / 100 : number)
        case "seek":
            let isPercentage = text.hasSuffix("%")
            guard let number = Double(isPercentage ? String(text.dropLast()) : text), number.isFinite else {
                throw MarginCLIError.invalidInput("Seek expects a fraction in 0...1 or a percentage in 0...100%.")
            }
            let fraction = isPercentage ? number / 100 : number
            guard (0...1).contains(fraction) else {
                throw MarginCLIError.invalidInput("Seek expects a fraction in 0...1 or a percentage in 0...100%.")
            }
            return String(fraction)
        case "page":
            switch lower {
            case "next", "first", "last": return lower
            case "previous", "prev": return "previous"
            default:
                guard let index = Int(text), index >= 0 else {
                    throw MarginCLIError.invalidInput("Invalid page '\(raw)'; expected a zero-based nonnegative index or next/previous/first/last.")
                }
                return String(index)
            }
        case "history":
            switch lower {
            case "back", "previous", "prev": return "back"
            case "forward", "next": return "forward"
            default: throw MarginCLIError.invalidInput("Invalid history direction '\(raw)'; expected back or forward.")
            }
        case "link-mode":
            switch lower {
            case "both", "bidirectional": return "both"
            case "documenttomap", "document-to-map", "doc-to-map": return "documentToMap"
            case "maptodocument", "map-to-document", "map-to-doc": return "mapToDocument"
            case "none", "off": return "none"
            default: throw MarginCLIError.invalidInput("Invalid link mode '\(raw)'; expected both, documentToMap, mapToDocument, or none.")
            }
        default: return text
        }
    }

    private static func booleanString(_ raw: String) throws -> String {
        switch raw.lowercased() {
        case "true", "1", "yes", "on", "show": return "true"
        case "false", "0", "no", "off", "hide": return "false"
        case "toggle": return "toggle"
        default: throw MarginCLIError.invalidInput("Invalid visibility '\(raw)'; expected show/hide, true/false, or toggle.")
        }
    }

    private static func booleanValue(_ value: String, key: String, expected: [String: MarginPreferenceRecord]) throws -> MarginPreferenceValue {
        if value == "toggle" {
            guard let record = expected[key], case let .boolean(current) = record.value else {
                throw MarginCLIError.invalidInput("'\(key)' is not a boolean preference.")
            }
            return .boolean(!current)
        }
        return try MarginPreferenceCatalog.definition(for: key).parse(value)
    }

    private static func readerPreferences(in db: MarginDatabase) throws -> [MarginPreferenceRecord] {
        let records = try MarginPreferenceCatalog.list(in: db)
        return records.filter { $0.category == "reader" || $0.key == "study.link-mode" }
    }

    private static func send(operation: String, value: String?, socketPath: String) -> IPCResponse? {
        var request = IPCRequest(action: .readerControl)
        request.readerCommand = operation
        request.readerValue = value
        return MarginIPCClient.send(request, socketPath: socketPath)
    }

    private static func sendLive(operation: String, value: String?, socketPath: String, fmt: MarginCLIFormatter) throws {
        guard let response = send(operation: operation, value: value, socketPath: socketPath) else {
            throw unavailable(socketPath)
        }
        try emitLive(response, socketPath: socketPath, fmt: fmt)
    }

    private static func emitLive(_ response: IPCResponse, socketPath: String, fmt: MarginCLIFormatter) throws {
        if response.ok && response.readerState == nil {
            throw MarginCLIError.executionFailed("The live workspace did not return reader state; the requested control is unconfirmed.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(response, socketPath: socketPath, fmt: fmt)
    }

    private static func unavailable(_ socketPath: String) -> MarginCLIError {
        .ipcUnavailable("No live reader acknowledgement at \(socketPath). Page/history/research/UI operations were not queued or performed.")
    }

    private static func emitPreferences(
        _ records: [MarginPreferenceRecord], command: String, message: String, fmt: MarginCLIFormatter
    ) throws {
        struct PersistedReaderResult: Codable {
            let ok: Bool
            let live: Bool
            let command: String
            let message: String
            let preferences: [MarginPreferenceRecord]
        }
        let payload = PersistedReaderResult(ok: true, live: false, command: command, message: message, preferences: records)
        try fmt.emitObject(payload, quietId: records.map(\.key).joined(separator: "\n"),
                           title: "Persisted Reader Preferences", fields: [("Message", message)] + records.map { ($0.key, $0.value.storageValue) })
    }

    private static func validateOptions(_ cmd: MarginCLIParsedCommand) throws {
        let globalValues: Set<String> = ["db", "database", "sock", "socket", "format"]
        let globalBooleans: Set<String> = ["json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version", "stdin", "persisted"]
        let supplied = Set(cmd.flags.keys).union(cmd.boolFlags)
        let unknown = supplied.filter { key in
            if key == "value" || globalValues.contains(key) || globalBooleans.contains(key) { return false }
            return !(key.hasPrefix("no-") && globalBooleans.contains(String(key.dropFirst(3))))
        }.sorted()
        guard unknown.isEmpty else {
            throw MarginCLIError.usage("Unsupported reader option(s): \(unknown.map { "--" + $0 }.joined(separator: ", ")).")
        }
        guard !cmd.boolFlags.contains("value"), cmd.allFlags("value").count <= 1 else {
            throw MarginCLIError.usage("--value requires exactly one value.")
        }
        for key in ["persisted", "no-persisted"] {
            if cmd.flags[key] != nil && cmd.boolValue("persisted") == nil {
                throw MarginCLIError.invalidInput("--\(key) requires true or false.")
            }
        }
    }
}
