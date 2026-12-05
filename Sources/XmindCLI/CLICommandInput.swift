import Foundation

func localURL(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
}

extension CLI {
    /// Forwarders may include argv[0] and place console flags on either side
    /// of it. Normalize that prefix before help, live injection, and execution.
    static func commandArguments(_ input: [String]) -> [String] {
        var args = routedArguments(input)
        if let first = args.first,
           (first as NSString).lastPathComponent == "aexus-xmind" {
            args.removeFirst()
            args = routedArguments(args)
        }
        return args
    }

    /// Move only leading console flags behind the command, before any literal
    /// argument terminator. This preserves nested options and their validation.
    static func routedArguments(_ input: [String]) -> [String] {
        var index = 0
        while input.indices.contains(index) {
            let token = input[index]
            guard token == "--json" || token == "-j" || token.hasPrefix("--json=") ||
                    token == "--quiet" || token.hasPrefix("--quiet=") else { break }
            index += 1
        }
        guard index > 0 else { return input }
        let prefix = Array(input.prefix(index))
        guard input.indices.contains(index) else { return ["help"] + prefix }
        guard input[index] != "--" else { return input }
        var result = Array(input.dropFirst(index))
        result.insert(contentsOf: prefix, at: result.firstIndex(of: "--") ?? result.endIndex)
        return result
    }

    /// Shared console flags keep errors, offline commands and live requests consistent.
    static func requestsJSON(_ arguments: [String]) -> Bool {
        var enabled = false
        for argument in arguments {
            if argument == "--" { break }
            if argument == "--json" || argument == "-j" { enabled = true }
            else if argument.hasPrefix("--json=") {
                enabled = (try? CLIOptions.flagValue(String(argument.dropFirst(7)), name: "json")) ?? true
            }
        }
        return enabled
    }

    static func consoleArguments(_ input: [String]) throws -> (arguments: [String], json: Bool, quiet: Bool) {
        var arguments: [String] = []
        var json = false
        var quiet = false
        var seen = Set<String>()
        for (index, token) in input.enumerated() {
            if token == "--" {
                arguments.append(contentsOf: input.dropFirst(index + 1))
                break
            }
            let raw = token == "-j" ? "--json" : token
            let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = parts.first, name == "--json" || name == "--quiet" else {
                arguments.append(token)
                continue
            }
            let key = String(name.dropFirst(2))
            guard seen.insert(key).inserted else { throw CLIError("Duplicate option --\(key)") }
            let value = parts.count == 1 ? true : try CLIOptions.flagValue(String(parts[1]), name: key)
            if key == "json" { json = value } else { quiet = value }
        }
        return (arguments, json, quiet)
    }

    /// Resolve the live workbook alias only in file arguments. Topic titles,
    /// queries and other text may contain the literal "@live" in either option form.
    private static func liveFileArguments(_ input: [String], command: String,
                                          options: CLIOptions, file: URL, alias: String) -> [String] {
        var result = input
        var positionalIndices: [Int] = []
        let fileOptions: Set<String> = ["file", "input", "output"]
        var index = 0
        while input.indices.contains(index) {
            let token = input[index]
            if token == "--" {
                positionalIndices.append(contentsOf: (index + 1)..<input.count)
                break
            }
            let raw: String?
            if token.hasPrefix("--") { raw = String(token.dropFirst(2)) }
            else { raw = CLIOptions.shortOptions[token] }
            guard let raw else {
                positionalIndices.append(index)
                index += 1
                continue
            }
            let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            // CLIOptions has already validated names, values and duplicate flags.
            guard let first = parts.first else {
                index += 1
                continue
            }
            let key = String(first)
            if parts.count == 2 {
                if fileOptions.contains(key), parts[1] == Substring(alias) {
                    result[index] = "--\(key)=" + file.path
                }
                index += 1
            } else if CLIOptions.booleanOptions.contains(key) {
                index += 1
            } else {
                if fileOptions.contains(key), input.indices.contains(index + 1),
                   input[index + 1] == alias {
                    result[index + 1] = file.path
                }
                index += 2
            }
        }

        func replaceFile(at position: Int) {
            guard positionalIndices.indices.contains(position) else { return }
            let argument = positionalIndices[position]
            if result[argument] == alias { result[argument] = file.path }
        }
        if command == "template-create" {
            // The first positional is the template ID unless --id supplies it.
            if options.value("file", "output") == nil {
                replaceFile(at: options.value("id") == nil ? 1 : 0)
            }
        } else {
            let hasInputOption = options.value("file", "input") != nil
            if !hasInputOption { replaceFile(at: 0) }
            if ["import", "apply", "export"].contains(command), options.value("output") == nil {
                replaceFile(at: hasInputOption ? 0 : 1)
            }
        }
        return result
    }

    /// Normalize aliases before deciding whether a command consumes a file or a sheet.
    /// This also keeps file-free catalog commands usable through live exec.
    static func liveArguments(_ input: [String], file: URL, sheetIndex: Int?, alias: String = "@live") throws -> [String] {
        let routed = commandArguments(input)
        guard let first = routed.first else { throw CLIError("live exec requires an offline CLI command") }
        guard first != "--" else { throw CLIError("Command required before --") }
        if ["help", "--help", "-h", "version", "--version"].contains(first.lowercased()) { return routed }
        var arguments = Array(routed.dropFirst())
        let command = canonicalCommand(first, args: &arguments)
        let originalOptions = try CLIOptions(arguments)
        let fileless: Set<String> = ["templates", "template-show", "theme-list", "marker-catalog", "style-list", "skeletons"]
        if fileless.contains(command) { return [command] + arguments }

        let inspections: Set<String> = ["info", "sheet-list", "list", "search", "show", "dump", "validate", "layout", "geometry", "structure-list", "export", "relationship-list", "boundary-list", "summary-list", "task-list", "marker-list"]
        let fileCommands = inspections.union(editCommands).union(["new", "import", "apply", "batch", "open", "showcase", "template-create"])
        if fileCommands.contains(command) {
            arguments = liveFileArguments(arguments, command: command, options: originalOptions, file: file, alias: alias)
        }
        let options = try CLIOptions(arguments)
        if fileCommands.contains(command), options.value("file", "input") == nil {
            if command == "template-create" {
                let explicitDestination = options.value("output") != nil
                    || options.positional.count >= (options.value("id") == nil ? 2 : 1)
                if !explicitDestination { arguments.insert(contentsOf: ["--file", file.path], at: 0) }
            } else if options.arg(0) != file.path {
                // Import can explicitly name both its source and live destination.
                let explicitImportSource = ["import", "apply"].contains(command)
                    && (options.positional.count >= 2 || (options.value("output") != nil && !options.positional.isEmpty))
                let explicitCreationOutput = ["new", "showcase"].contains(command) && options.value("output") != nil
                if !explicitImportSource && !explicitCreationOutput { arguments.insert(file.path, at: 0) }
            }
        }

        let resolved = try CLIOptions(arguments)
        let source = resolved.value("file", "input") ?? resolved.arg(0)
        let targetsLiveWorkbook = source.map { localURL($0).standardizedFileURL == file.standardizedFileURL } ?? false
        let sheetCommands = editCommands.union(["batch", "list", "search", "show", "layout", "geometry", "structure-list", "relationship-list", "boundary-list", "summary-list", "task-list", "marker-list"])
        if targetsLiveWorkbook, sheetCommands.contains(command), options.value("sheet") == nil, !options.has("all"), let sheetIndex {
            guard sheetIndex >= 0, sheetIndex < Int.max else { throw CLIError("Invalid active sheet index", code: .failure) }
            let insertion = arguments.firstIndex(of: "--") ?? arguments.endIndex
            arguments.insert(contentsOf: ["--sheet", String(sheetIndex + 1)], at: insertion)
        }
        return [command] + arguments
    }

    static func canonicalCommand(_ name: String, args: inout [String]) -> String {
        var command = name.lowercased()
        if ["node", "topic", "sheet", "relationship", "relation", "boundary", "summary", "map", "template", "structure", "theme", "marker", "task", "style", "workbook", "outline"].contains(command) {
            let group = command
            let action = args.first.flatMap { $0.hasPrefix("-") ? nil : $0.lowercased() } ?? "list"
            if !args.isEmpty && !args[0].hasPrefix("-") { args.removeFirst() }
            switch group {
            case "workbook":
                let operations = ["new":"new", "open":"open", "info":"info", "validate":"validate", "list":"sheet-list",
                                  "template-list":"templates", "create-from-template":"template-create"]
                command = operations[action] ?? "workbook-\(action)"
            case "topic", "node":
                switch action {
                case "reparent", "reorder": command = "move"
                case "detach-floating":
                    command = "move"
                    if !args.prefix(while: { $0 != "--" }).contains(where: { $0 == "--detached" || $0.hasPrefix("--detached=") }) {
                        args.insert("--detached", at: args.firstIndex(of: "--") ?? args.endIndex)
                    }
                case "fold": command = "collapse"
                case "style", "structure", "note", "label", "marker", "task", "link", "image", "equation", "callout":
                    command = "update"
                case "filter": command = "search"
                default: command = action
                }
            case "sheet":
                command = ["reorder":"sheet-move", "theme":"sheet-update"][action] ?? "sheet-\(action)"
            case "relation": command = "relationship-\(action)"
            case "outline": command = action == "export-outline" ? "export" : "outline-\(action)"
            default: command = "\(group)-\(action)"
            }
        }
        let aliases: [String: String] = ["template-list":"templates", "template-new":"template-create", "template-info":"template-show", "structures":"skeletons", "structure-geometry":"geometry", "structure-inspect":"geometry", "structure-set":"update", "structure-update":"update", "create":"new", "add-topic":"add", "add-child":"add", "add-node":"add", "themes":"theme-list", "styles":"style-list", "tasks":"task-list", "markers":"marker-list", "parent":"add-parent", "sibling":"add-sibling", "delete":"remove", "rm":"remove", "delete-topic":"remove", "edit":"update", "set":"update", "get":"show", "tree":"list", "topics":"list", "ls":"list", "copy":"duplicate", "sheet-delete":"sheet-remove", "sheet-create":"sheet-add", "sheet-set":"sheet-update", "map-set":"sheet-update", "map-update":"sheet-update", "map-info":"info", "map-list":"sheet-list", "relationship-delete":"relationship-remove", "boundary-delete":"boundary-remove", "summary-delete":"summary-remove", "json":"dump", "from-json":"import", "to-json":"dump"]
        return aliases[command] ?? command
    }

    static let editCommands: Set<String> = ["add", "rename", "update", "remove", "move", "duplicate", "collapse", "expand", "replace", "sheet-add", "sheet-rename", "sheet-remove", "sheet-update", "sheet-duplicate", "sheet-move", "relationship-add", "relationship-update", "relationship-remove", "boundary-add", "boundary-update", "boundary-remove", "summary-add", "summary-update", "summary-remove", "add-parent", "add-sibling", "marker-add", "marker-remove", "sheet-template"]
}
