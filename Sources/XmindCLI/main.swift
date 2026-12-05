import Foundation
import XmindCore
import XmindCodec
import Darwin

private let liveUsage = """
Usage: aexus-xmind live COMMAND [ARGUMENTS] [--json] [--quiet]

  Status:      ping | status | snapshot
  Documents:   home | show-home | resume-document | close-document
               next-document | previous-document
               open PATH | save [PATH] | new [TITLE] | showcase
  Templates:   templates | close-templates | template ID | template-sheet ID
  Selection:   select [TOPIC] | focus [TOPIC] | focus-branch [TOPIC]
  Sheets:      sheet INDEX | sheet-add [TITLE]
  Topics:      child [TITLE] | sibling [TITLE] | parent | rename TITLE | delete
               collapse | undo | redo
  Annotations: relationship [SOURCE TARGET [TITLE]] | boundary | summary | callout [TEXT]
  Appearance:  skeleton STRUCTURE | map-skeleton STRUCTURE | branch-skeleton STRUCTURE
               theme THEME | query [TEXT]
  View:        view MODE | set-view MODE | fit | zoom FACTOR
               outline | tasks | pitch | zen | close-mode | minimap
  Panels:      inspector | find | details | marker | insert | close-insert
  Native UI:   gesture ACTION [ARGUMENTS] | capture PATH
  Offline CLI: exec COMMAND [ARGUMENTS]

MODE is map, outline, pitch, zen or tasks. Zoom uses a scale (1 = 100%).
Document navigation, panels and native UI commands require the native application.
Model commands can also target an isolated headless-session.
Use -- before literal command arguments that begin with '-'.
Within exec, @live is a file alias in input/output paths; titles and notes keep it literally.
Examples:
  aexus-xmind live set-view outline --json
  aexus-xmind live exec update --id root --title @live
  aexus-xmind live exec export @live --format svg --output map.svg
"""

/// Find only the outer live command. Nested offline arguments belong to CLIOptions.
private func liveCommandIndex(_ input: [String]) -> Int? {
    var index = 0
    while input.indices.contains(index) {
        let value = input[index]
        if value == "--" { return input.indices.contains(index + 1) ? index + 1 : nil }
        if value == "-j" || value == "--json" || value.hasPrefix("--json=") ||
            value == "--quiet" || value.hasPrefix("--quiet=") {
            index += 1
        } else {
            return index
        }
    }
    return nil
}

private func liveHelpRequested(_ input: [String]) -> Bool {
    input.prefix(while: { $0 != "--" }).contains { $0 == "--help" || $0 == "-h" }
}

/// A help flag must survive the same option parsing as the offline command.
/// Literal values after -- or in fields such as --title are not help requests.
func offlineHelpOrVersionRequested(_ input: [String]) -> Bool {
    let args = CLI.commandArguments(input)
    guard let first = args.first else { return true }
    guard first != "--" else { return false }
    if ["help", "--help", "-h", "version", "--version"].contains(first.lowercased()) { return true }
    guard let options = try? CLIOptions(Array(args.dropFirst())) else { return false }
    return options.has("help")
}

private func checkLiveResponse(_ response: LiveResponse) throws {
    guard response.ok else { throw CLIError(response.message, code: .liveRejected) }
}

func live(_ input: [String]) throws {
    if let commandIndex = liveCommandIndex(input), input[commandIndex].lowercased() == "exec" {
        var offline = Array(input.dropFirst(commandIndex + 1))
        guard !offline.isEmpty else { throw CLIError("live exec requires an offline CLI command") }

        // Preserve nested CLI options verbatim, including explicit false values and
        // literal arguments after --. Move only outer console flags into its scope.
        var prefix = Array(input.prefix(commandIndex))
        if prefix.last == "--" { prefix.removeLast() }
        if !prefix.isEmpty {
            _ = try CLI.consoleArguments(prefix)
            offline.insert(contentsOf: prefix, at: offline.firstIndex(of: "--") ?? offline.endIndex)
        }

        if offlineHelpOrVersionRequested(offline) {
            try CLI.run(offline)
            return
        }

        let snapshot = try LiveIPC.request(.init(["snapshot"]))
        try checkLiveResponse(snapshot)
        guard let book = snapshot.workbook else {
            throw CLIError("Live snapshot did not include a workbook", code: .failure)
        }
        guard let sessionID = snapshot.sessionID, let revision = snapshot.revision else {
            throw CLIError("Live snapshot did not include its session identity and revision", code: .failure)
        }
        try CLI.runOnWorkbook(offline, workbook: book, sheetIndex: snapshot.sheetIndex, alias: "@live") { after in
            let response = try LiveIPC.request(.init(
                ["apply"], workbook: after, revision: revision, sessionID: sessionID
            ))
            try checkLiveResponse(response)
        }
        return
    }

    let console = try CLI.consoleArguments(input)
    var requestArgs = console.arguments
    guard let first = requestArgs.first, !["help", "--help", "-h"].contains(first.lowercased()),
          !liveHelpRequested(input) else {
        try CLI.writeHelp(liveUsage, command: "live", json: console.json, quiet: console.quiet)
        return
    }
    let command = first.lowercased()
    requestArgs[0] = command
    if ["open", "save", "capture"].contains(command), requestArgs.count > 1 {
        guard !requestArgs[1].isEmpty else { throw CLIError("File path must not be empty") }
        let path = (requestArgs[1] as NSString).expandingTildeInPath
        requestArgs[1] = URL(fileURLWithPath: path).standardizedFileURL.path
    }

    let response = try LiveIPC.request(.init(requestArgs))
    try checkLiveResponse(response)
    guard console.json || !console.quiet else { return }
    if console.json || response.workbook != nil {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(response), as: UTF8.self))
    } else {
        print(response.message)
    }
}

private func liveGroup(_ input: [String], command: String, commands: Set<String>, usage: String) throws {
    let console = try CLI.consoleArguments(input)
    guard let first = console.arguments.first,
          !["help", "--help", "-h"].contains(first.lowercased()),
          !liveHelpRequested(input) else {
        try CLI.writeHelp(usage, command: command, json: console.json, quiet: console.quiet)
        return
    }
    guard commands.contains(first.lowercased()) else { throw CLIError(usage) }
    try live(input)
}

let rawArguments = Array(CommandLine.arguments.dropFirst())
let arguments = CLI.routedArguments(rawArguments)
do {
    switch arguments.first?.lowercased() {
    case "ui-snapshot":
        try UISnapshot.run(Array(arguments.dropFirst()))
    case "headless-session":
        try HeadlessSession.run(Array(arguments.dropFirst()))
    case "history":
        try liveGroup(Array(arguments.dropFirst()), command: "history", commands: ["undo", "redo"],
                      usage: "Usage: aexus-xmind history undo|redo [--json] [--quiet] (live session)")
    case "mode":
        try liveGroup(Array(arguments.dropFirst()), command: "mode", commands: ["set-view", "focus-branch", "zoom", "fit", "status"],
                      usage: "Usage: aexus-xmind mode set-view|focus-branch|zoom|fit|status [arguments] [--json] [--quiet] (live session)")
    case "live":
        try live(Array(arguments.dropFirst()))
    case "study":
        try CLI.runStudy(Array(arguments.dropFirst()))
    default:
        try CLI.run(arguments)
    }
} catch {
    let message = error.localizedDescription
    if CLI.requestsJSON(rawArguments),
       let data = try? JSONSerialization.data(withJSONObject: CLI.errorPayload(error), options: [.sortedKeys]) {
        print(String(decoding: data, as: UTF8.self))
    } else {
        FileHandle.standardError.write(Data(("aexus-xmind: " + message + "\n").utf8))
    }
    exit(1)
}
