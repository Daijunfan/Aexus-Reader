import Foundation

enum CLIErrorCode: String, Sendable {
    case invalidArguments = "invalid_arguments"
    case inputNotFound = "input_not_found"
    case inputError = "input_error"
    case ioError = "io_error"
    case archiveError = "archive_error"
    case decodingError = "decoding_error"
    case liveRejected = "live_rejected"
    case revisionConflict = "revision_conflict"
    case failure = "failure"
}

struct CLIError: LocalizedError, Sendable {
    let message: String
    let code: CLIErrorCode
    init(_ message: String, code: CLIErrorCode = .invalidArguments) {
        self.message = message
        self.code = code
    }
    var errorDescription: String? { message }
}

struct CLIOptions {
    let positional: [String]
    let options: [String: String]
    let flags: Set<String>
    let specified: Set<String>

    static let booleanOptions: Set<String> = ["json", "transparent", "force", "help", "all", "recursive", "detached", "quiet", "case-sensitive", "strict", "reveal", "geometry", "dry-run", "details", "recent", "copy", "stdin"]
    static let shortOptions: [String: String] = ["-h":"help", "-j":"json", "-o":"output", "-f":"format", "-t":"title", "-p":"parent", "-s":"sheet", "-i":"input", "-q":"query"]

    static func flagValue(_ raw: String, name: String) throws -> Bool {
        switch raw.lowercased() {
        case "true", "1", "yes", "on": return true
        case "false", "0", "no", "off": return false
        default: throw CLIError("Expected boolean for --\(name)")
        }
    }

    init(_ args: [String]) throws {
        var positional: [String] = []
        var options: [String: String] = [:]
        var flags: Set<String> = []
        var index = 0
        var seen: Set<String> = []
        while index < args.count {
            let token = args[index]
            index += 1
            if token == "--" {
                positional += args.dropFirst(index)
                break
            }
            let raw: String
            if token.hasPrefix("--") {
                raw = String(token.dropFirst(2))
            } else if let alias = Self.shortOptions[token] {
                raw = alias
            } else {
                if token.hasPrefix("-"), token != "-", Double(token) == nil {
                    throw CLIError("Unknown option '\(token)'. Use -- before a positional value starting with '-'.")
                }
                positional.append(token)
                continue
            }
            let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, !first.isEmpty else { throw CLIError("Invalid empty option") }
            let key = String(first)
            guard seen.insert(key).inserted else { throw CLIError("Duplicate option --\(key)") }
            if Self.booleanOptions.contains(key) {
                let enabled = parts.count == 1 ? true : try Self.flagValue(String(parts[1]), name: key)
                if enabled { flags.insert(key) }
            } else if parts.count == 2 {
                options[key] = String(parts[1])
            } else {
                guard index < args.count, !args[index].hasPrefix("--"), Self.shortOptions[args[index]] == nil else {
                    throw CLIError("Missing value for --\(key)")
                }
                options[key] = args[index]
                index += 1
            }
        }
        guard options["file"] == nil || options["input"] == nil else {
            throw CLIError("Use either --file or --input, not both")
        }
        if let file = options["file"] ?? options["input"] { positional.insert(file, at: 0) }
        self.positional = positional
        self.options = options
        self.flags = flags
        self.specified = seen
    }

    func value(_ names: String...) -> String? {
        for name in names { if let value = options[name] { return value } }
        return nil
    }

    func require(_ names: String..., at index: Int? = nil) throws -> String {
        for name in names { if let value = options[name] { return value } }
        if let index, positional.indices.contains(index) { return positional[index] }
        throw CLIError("Missing --\(names.first ?? "value")")
    }

    func has(_ key: String) -> Bool { flags.contains(key) }
    func arg(_ index: Int) -> String? { positional.indices.contains(index) ? positional[index] : nil }
    func check(_ allowed: Set<String>, flags allowedFlags: Set<String> = []) throws {
        // Explicit false flags still need command-specific validation.
        let invalid = specified.subtracting(allowed.union(allowedFlags).union(["help", "json", "quiet"]))
        if let key = invalid.sorted().first { throw CLIError("Unknown option --\(key) for this command") }
    }
    func checkPositionals(maximum: Int) throws {
        guard positional.count <= maximum else { throw CLIError("Unexpected positional argument '\(positional[maximum])'") }
    }
}
