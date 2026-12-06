import Foundation
import MarginCore

/// Typed application preferences; the dispatcher owns the settings / prefs aliases.
public enum MarginCLISettingsCommand {
    public static func run(cmd: MarginCLIParsedCommand, db: MarginDatabase, socketPath: String? = nil, fmt: MarginCLIFormatter) throws {
        do {
            try runValidated(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)
        } catch let error as MarginPreferenceError {
            switch error {
            case .unknownKey: throw MarginCLIError.notFound(error.localizedDescription)
            case .invalidValue: throw MarginCLIError.invalidInput(error.localizedDescription)
            case .persistenceFailed: throw MarginCLIError.executionFailed(error.localizedDescription)
            }
        }
    }

    private static func runValidated(cmd: MarginCLIParsedCommand, db: MarginDatabase, socketPath: String?, fmt: MarginCLIFormatter) throws {
        let action = cmd.positional(1)?.lowercased() ?? "list"
        if cmd.globals.readStdin && action != "set" {
            throw MarginCLIError.usage("--stdin is supported by settings set <key> only.")
        }
        switch action {
        case "list":
            try validateOptions(cmd, allowed: ["category", "group"])
            guard cmd.positionals.count <= 2 else {
                throw MarginCLIError.usage("Usage: settings list [--category theme|reader|excerpt|map|review|study|research]")
            }
            let category = cmd.flag("category", "group")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let category, !MarginPreferenceCatalog.categories.contains(category) {
                throw MarginCLIError.invalidInput("Unknown category '\(category)'; choose \(MarginPreferenceCatalog.categories.joined(separator: ", ")).")
            }
            let records = try MarginPreferenceCatalog.list(in: db, category: category)
            try emitList(records, fmt: fmt)

        case "get":
            try validateOptions(cmd, allowed: [])
            guard cmd.positionals.count == 3, let key = cmd.positional(2) else {
                throw MarginCLIError.usage("Usage: settings get <key>")
            }
            let record = try MarginPreferenceCatalog.get(key, in: db)
            try emit(record, action: "Preference", quietValue: true, fmt: fmt)

        case "set":
            try validateOptions(cmd, allowed: ["value"])
            guard (3...4).contains(cmd.positionals.count), let key = cmd.positional(2) else {
                throw MarginCLIError.usage("Usage: settings set <key> <value> | --value <value> | --stdin")
            }
            let positional = cmd.positional(3)
            let flag = cmd.flag("value")
            let sourceCount = (positional == nil ? 0 : 1) + (flag == nil ? 0 : 1) + (cmd.globals.readStdin ? 1 : 0)
            guard sourceCount == 1 else {
                throw MarginCLIError.usage("Provide exactly one value: positional, --value, or --stdin.")
            }
            let definition = try MarginPreferenceCatalog.definition(for: key)
            let value: String
            if cmd.globals.readStdin { value = try readStdinValue(for: definition) }
            else { value = positional ?? flag ?? "" }
            let record = try MarginPreferenceCatalog.set(definition.key, value: value, in: db)
            syncLiveGUIIfReachable(db: db, socketPath: socketPath)
            try emit(record, action: "Preference Saved", quietValue: false, fmt: fmt)

        case "reset":
            try validateOptions(cmd, allowed: ["all", "no-all"])
            guard (2...3).contains(cmd.positionals.count) else {
                throw MarginCLIError.usage("Usage: settings reset <key> | --all")
            }
            let key = cmd.positional(2)
            let all = cmd.hasFlag("all")
            guard !(all && key != nil) else {
                throw MarginCLIError.usage("Choose either a single preference or --all.")
            }
            let keys: [String]
            if all { keys = MarginPreferenceCatalog.definitions.map(\.key) }
            else if let key { keys = [key] }
            else { throw MarginCLIError.usage("Usage: settings reset <key> | --all") }
            let records = try MarginPreferenceCatalog.reset(keys, in: db)
            syncLiveGUIIfReachable(db: db, socketPath: socketPath)
            if all { try emitList(records, fmt: fmt) }
            else if let record = records.first {
                try emit(record, action: "Preference Reset", quietValue: false, fmt: fmt)
            }

        default:
            throw MarginCLIError.usage("Unknown settings command '\(action)'. Use list, get, set, or reset.")
        }
    }

    private static func syncLiveGUIIfReachable(db: MarginDatabase, socketPath: String?) {
        db.postDarwinChangedNotification()
        let resolvedSocket = socketPath ?? MarginIPC.defaultSocketPath
        _ = MarginIPCClient.send(IPCRequest(action: .reloadDatabase), socketPath: resolvedSocket, timeoutMs: 300)
    }

    private static func validateOptions(_ cmd: MarginCLIParsedCommand, allowed: Set<String>) throws {
        let globalValues: Set<String> = ["db", "database", "sock", "socket", "format"]
        let globalBooleans: Set<String> = [
            "json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color",
            "ansi", "force-color", "help", "version", "stdin"
        ]
        let supplied = Set(cmd.flags.keys).union(cmd.boolFlags)
        let unknown = supplied.filter { key in
            if allowed.contains(key) || globalValues.contains(key) || globalBooleans.contains(key) { return false }
            return !(key.hasPrefix("no-") && globalBooleans.contains(String(key.dropFirst(3))))
        }.sorted()
        guard unknown.isEmpty else {
            throw MarginCLIError.usage("Unsupported settings option(s): \(unknown.map { "--" + $0 }.joined(separator: ", ")).")
        }
        for key in ["category", "group", "value"] where allowed.contains(key) {
            if cmd.boolFlags.contains(key) {
                throw MarginCLIError.usage("--\(key) requires a value.")
            }
            if cmd.allFlags(key).count > 1 {
                throw MarginCLIError.usage("Pass --\(key) only once.")
            }
        }
        if allowed.contains("category"), cmd.allFlags("category", "group").count > 1 {
            throw MarginCLIError.usage("Pass one --category (or --group) filter.")
        }
    }

    private struct StdinPreference: Decodable {
        let key: String?
        let value: MarginPreferenceValue
    }

    private static func readStdinValue(for definition: MarginPreferenceDefinition) throws -> String {
        guard let input = MarginCLIStdin.readAvailableText()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !input.isEmpty else {
            throw MarginCLIError.invalidInput("No preference value received on standard input.")
        }
        let data = Data(input.utf8)
        let decoder = JSONDecoder()
        if input.hasPrefix("{") {
            guard let payload = try? decoder.decode(StdinPreference.self, from: data) else {
                throw MarginCLIError.invalidInput("Expected one JSON object with a scalar value field and an optional matching key.")
            }
            if let key = payload.key, try MarginPreferenceCatalog.definition(for: key).key != definition.key {
                throw MarginCLIError.invalidInput("The standard-input key does not match '\(definition.key)'.")
            }
            return payload.value.storageValue
        }
        if input.hasPrefix("[") || input == "null" {
            throw MarginCLIError.invalidInput("Expected one scalar value or one preference object; arrays and null are not accepted.")
        }
        if let scalar = try? decoder.decode(MarginPreferenceValue.self, from: data) { return scalar.storageValue }
        if input.hasPrefix("\"") {
            throw MarginCLIError.invalidInput("Invalid JSON string on standard input.")
        }
        return input
    }

    private static func emitList(_ records: [MarginPreferenceRecord], fmt: MarginCLIFormatter) throws {
        try fmt.emitList(
            records, quietIds: records.map(\.key),
            headers: ["KEY", "TYPE", "VALUE", "DEFAULT", "SOURCE"],
            rows: records.map { [$0.key, $0.type.rawValue, $0.value.storageValue, $0.defaultValue.storageValue, $0.source] },
            emptyMessage: "No preferences in this category."
        )
    }

    private static func emit(
        _ record: MarginPreferenceRecord, action: String, quietValue: Bool, fmt: MarginCLIFormatter
    ) throws {
        var fields = [
            ("Key", record.key), ("Category", record.category), ("Type", record.type.rawValue),
            ("Value", record.value.storageValue), ("Default", record.defaultValue.storageValue),
            ("Source", record.source)
        ]
        if !record.choices.isEmpty { fields.append(("Choices", record.choices.joined(separator: ", "))) }
        if let minimum = record.minimum, let maximum = record.maximum {
            fields.append(("Range", "\(minimum)...\(maximum)"))
        }
        if record.source == "default-invalid" || record.source == "clamped", let raw = record.storedValue {
            fields.append(("Stored Value", raw))
        }
        try fmt.emitObject(
            record, quietId: quietValue ? record.value.storageValue : record.key,
            title: action, fields: fields
        )
    }
}
