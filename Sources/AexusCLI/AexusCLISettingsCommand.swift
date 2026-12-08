import Foundation
import AexusCore

/// Typed application preferences; the dispatcher owns the settings / prefs aliases.
public enum AexusCLISettingsCommand {
    public static func run(cmd: AexusCLIParsedCommand, db: AexusDatabase, socketPath: String? = nil, fmt: AexusCLIFormatter) throws {
        do {
            try runValidated(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)
        } catch let error as AexusPreferenceError {
            switch error {
            case .unknownKey: throw AexusCLIError.notFound(error.localizedDescription)
            case .invalidValue: throw AexusCLIError.invalidInput(error.localizedDescription)
            case .persistenceFailed: throw AexusCLIError.executionFailed(error.localizedDescription)
            }
        }
    }

    private static func runValidated(cmd: AexusCLIParsedCommand, db: AexusDatabase, socketPath: String?, fmt: AexusCLIFormatter) throws {
        let action = cmd.positional(1)?.lowercased() ?? "list"
        if cmd.globals.readStdin && action != "set" {
            throw AexusCLIError.usage("--stdin is supported by settings set <key> only.")
        }
        switch action {
        case "list":
            try validateOptions(cmd, allowed: ["category", "group"])
            guard cmd.positionals.count <= 2 else {
                throw AexusCLIError.usage("Usage: settings list [--category theme|reader|excerpt|map|review|study|research]")
            }
            let category = cmd.flag("category", "group")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let category, !AexusPreferenceCatalog.categories.contains(category) {
                throw AexusCLIError.invalidInput("Unknown category '\(category)'; choose \(AexusPreferenceCatalog.categories.joined(separator: ", ")).")
            }
            let records = try AexusPreferenceCatalog.list(in: db, category: category)
            try emitList(records, fmt: fmt)

        case "get":
            try validateOptions(cmd, allowed: [])
            guard cmd.positionals.count == 3, let key = cmd.positional(2) else {
                throw AexusCLIError.usage("Usage: settings get <key>")
            }
            let record = try AexusPreferenceCatalog.get(key, in: db)
            try emit(record, action: "Preference", quietValue: true, fmt: fmt)

        case "set":
            try validateOptions(cmd, allowed: ["value"])
            guard (3...4).contains(cmd.positionals.count), let key = cmd.positional(2) else {
                throw AexusCLIError.usage("Usage: settings set <key> <value> | --value <value> | --stdin")
            }
            let positional = cmd.positional(3)
            let flag = cmd.flag("value")
            let sourceCount = (positional == nil ? 0 : 1) + (flag == nil ? 0 : 1) + (cmd.globals.readStdin ? 1 : 0)
            guard sourceCount == 1 else {
                throw AexusCLIError.usage("Provide exactly one value: positional, --value, or --stdin.")
            }
            let definition = try AexusPreferenceCatalog.definition(for: key)
            let value: String
            if cmd.globals.readStdin { value = try readStdinValue(for: definition) }
            else { value = positional ?? flag ?? "" }
            let record = try AexusPreferenceCatalog.set(definition.key, value: value, in: db)
            syncLiveGUIIfReachable(db: db, socketPath: socketPath)
            try emit(record, action: "Preference Saved", quietValue: false, fmt: fmt)

        case "reset":
            try validateOptions(cmd, allowed: ["all", "no-all"])
            guard (2...3).contains(cmd.positionals.count) else {
                throw AexusCLIError.usage("Usage: settings reset <key> | --all")
            }
            let key = cmd.positional(2)
            let all = cmd.hasFlag("all")
            guard !(all && key != nil) else {
                throw AexusCLIError.usage("Choose either a single preference or --all.")
            }
            let keys: [String]
            if all { keys = AexusPreferenceCatalog.definitions.map(\.key) }
            else if let key { keys = [key] }
            else { throw AexusCLIError.usage("Usage: settings reset <key> | --all") }
            let records = try AexusPreferenceCatalog.reset(keys, in: db)
            syncLiveGUIIfReachable(db: db, socketPath: socketPath)
            if all { try emitList(records, fmt: fmt) }
            else if let record = records.first {
                try emit(record, action: "Preference Reset", quietValue: false, fmt: fmt)
            }

        default:
            throw AexusCLIError.usage("Unknown settings command '\(action)'. Use list, get, set, or reset.")
        }
    }

    private static func syncLiveGUIIfReachable(db: AexusDatabase, socketPath: String?) {
        db.postDarwinChangedNotification()
        let resolvedSocket = socketPath ?? AexusIPC.defaultSocketPath
        _ = AexusIPCClient.send(IPCRequest(action: .reloadDatabase), socketPath: resolvedSocket, timeoutMs: 300)
    }

    private static func validateOptions(_ cmd: AexusCLIParsedCommand, allowed: Set<String>) throws {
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
            throw AexusCLIError.usage("Unsupported settings option(s): \(unknown.map { "--" + $0 }.joined(separator: ", ")).")
        }
        for key in ["category", "group", "value"] where allowed.contains(key) {
            if cmd.boolFlags.contains(key) {
                throw AexusCLIError.usage("--\(key) requires a value.")
            }
            if cmd.allFlags(key).count > 1 {
                throw AexusCLIError.usage("Pass --\(key) only once.")
            }
        }
        if allowed.contains("category"), cmd.allFlags("category", "group").count > 1 {
            throw AexusCLIError.usage("Pass one --category (or --group) filter.")
        }
    }

    private struct StdinPreference: Decodable {
        let key: String?
        let value: AexusPreferenceValue
    }

    private static func readStdinValue(for definition: AexusPreferenceDefinition) throws -> String {
        guard let input = AexusCLIStdin.readAvailableText()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !input.isEmpty else {
            throw AexusCLIError.invalidInput("No preference value received on standard input.")
        }
        let data = Data(input.utf8)
        let decoder = JSONDecoder()
        if input.hasPrefix("{") {
            guard let payload = try? decoder.decode(StdinPreference.self, from: data) else {
                throw AexusCLIError.invalidInput("Expected one JSON object with a scalar value field and an optional matching key.")
            }
            if let key = payload.key, try AexusPreferenceCatalog.definition(for: key).key != definition.key {
                throw AexusCLIError.invalidInput("The standard-input key does not match '\(definition.key)'.")
            }
            return payload.value.storageValue
        }
        if input.hasPrefix("[") || input == "null" {
            throw AexusCLIError.invalidInput("Expected one scalar value or one preference object; arrays and null are not accepted.")
        }
        if let scalar = try? decoder.decode(AexusPreferenceValue.self, from: data) { return scalar.storageValue }
        if input.hasPrefix("\"") {
            throw AexusCLIError.invalidInput("Invalid JSON string on standard input.")
        }
        return input
    }

    private static func emitList(_ records: [AexusPreferenceRecord], fmt: AexusCLIFormatter) throws {
        try fmt.emitList(
            records, quietIds: records.map(\.key),
            headers: ["KEY", "TYPE", "VALUE", "DEFAULT", "SOURCE"],
            rows: records.map { [$0.key, $0.type.rawValue, $0.value.storageValue, $0.defaultValue.storageValue, $0.source] },
            emptyMessage: "No preferences in this category."
        )
    }

    private static func emit(
        _ record: AexusPreferenceRecord, action: String, quietValue: Bool, fmt: AexusCLIFormatter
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
