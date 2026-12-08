import Foundation
import AexusCore

/// Browser requests are distinct from selected-text handoff. An IPC acknowledgement
/// can confirm a queued request; only the native browser consumer can confirm work.
enum AexusCLIResearchBrowserCommand {
    static func run(cmd: AexusCLIParsedCommand, socketPath: String, fmt: AexusCLIFormatter) throws {
        try validateOptions(cmd)
        guard let rawAction = cmd.positional(2) else {
            throw AexusCLIError.usage("Usage: reader browser <search|back|forward|reload|stop|save-pdf> [query] [--out <absolute-path>] [--wait <seconds>].")
        }
        let canonical = ["savepdf": "save-pdf", "save": "save-pdf"][rawAction.lowercased()] ?? rawAction.lowercased()
        guard let action = ResearchBrowserAction(rawValue: canonical) else {
            throw AexusCLIError.invalidInput("Unknown browser action '\(rawAction)'. Expected search, back, forward, reload, stop, or save-pdf.")
        }
        guard cmd.positionals.count <= (action == .search ? 4 : 3) else {
            throw AexusCLIError.usage("Unexpected positional arguments for browser \(canonical).")
        }
        guard !(cmd.positional(3) != nil && cmd.flag("query") != nil) else {
            throw AexusCLIError.usage("Provide one search query, positional or --query.")
        }
        let query = (cmd.positional(3) ?? cmd.flag("query"))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if action == .search {
            guard let query, !query.isEmpty else {
                throw AexusCLIError.invalidInput("Browser search requires a nonempty query.")
            }
        } else if query != nil {
            throw AexusCLIError.usage("--query is valid only for browser search.")
        }
        let outputPath: String?
        if action == .savePDF {
            guard let rawPath = cmd.flag("out"), !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AexusCLIError.usage("Browser save-pdf requires an explicit --out <absolute-pdf-path>.")
            }
            let expanded = (rawPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                throw AexusCLIError.invalidInput("Browser PDF output must be an explicit absolute path.")
            }
            outputPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
        } else {
            guard cmd.flag("out") == nil else {
                throw AexusCLIError.usage("--out is valid only for browser save-pdf.")
            }
            outputPath = nil
        }
        let waitSeconds: Double
        if let rawWait = cmd.flag("wait") {
            guard let parsed = Double(rawWait), parsed.isFinite, (0...10).contains(parsed) else {
                throw AexusCLIError.invalidInput("--wait must be a finite number between 0 and 10 seconds.")
            }
            waitSeconds = parsed
        } else {
            waitSeconds = 0
        }

        var request = IPCRequest(action: .readerControl)
        request.readerCommand = "browser"
        request.readerValue = query
        request.researchBrowserAction = action
        request.researchBrowserOutputPath = outputPath
        guard var response = AexusIPCClient.send(request, socketPath: socketPath) else {
            throw AexusCLIError.ipcUnavailable("Browser request acknowledgement was not received. The request was not retried and execution is unconfirmed.")
        }
        guard response.ok else { throw AexusCLIError.executionFailed(response.message) }
        guard var result = response.readerState?.researchBrowserResult,
              response.readerState?.researchBrowserRequestID == result.requestID.uuidString else {
            throw AexusCLIError.executionFailed("The workspace returned no matching typed browser request result; execution is unconfirmed.")
        }
        let requestID = result.requestID
        if waitSeconds > 0 && result.status == .queued {
            let deadline = Date().addingTimeInterval(waitSeconds)
            while Date() < deadline && result.status == .queued {
                Thread.sleep(forTimeInterval: min(0.05, max(0, deadline.timeIntervalSinceNow)))
                guard let status = AexusIPCClient.send(
                    IPCRequest(action: .status), socketPath: socketPath, timeoutMs: 250
                ), status.ok else { break }
                guard let current = status.readerState?.researchBrowserResult,
                      current.requestID == requestID else {
                    throw AexusCLIError.executionFailed("Browser request was replaced before its completion could be confirmed.")
                }
                response = status
                result = current
            }
        }

        struct BrowserDelivery: Codable {
            let ok: Bool
            let action: String
            let requestID: String
            let status: String
            let queued: Bool
            let executed: Bool
            let message: String
            let outputPath: String?
            let result: ResearchBrowserCommandResult
            let response: IPCResponse
        }
        let payload = BrowserDelivery(
            ok: result.status != .failed, action: action.rawValue,
            requestID: requestID.uuidString, status: result.status.rawValue,
            queued: result.status == .queued, executed: result.status == .executed,
            message: result.message, outputPath: result.outputPath,
            result: result, response: response
        )
        try fmt.emitObject(
            payload, quietId: payload.requestID,
            title: result.status == .queued ? "Queued Research Browser Request" : "Research Browser Result",
            fields: [("Action", payload.action), ("Status", payload.status), ("Request", payload.requestID),
                     ("Message", payload.message), ("Output", payload.outputPath ?? "—")]
        )
        if result.status == .failed { throw AexusCLIError.executionFailed(result.message) }
    }

    private static func validateOptions(_ cmd: AexusCLIParsedCommand) throws {
        let values: Set<String> = ["db", "database", "sock", "socket", "format", "query", "out", "wait"]
        let booleans: Set<String> = ["json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version"]
        let unknown = Set(cmd.flags.keys).union(cmd.boolFlags).filter { key in
            if values.contains(key) || booleans.contains(key) { return false }
            return !(key.hasPrefix("no-") && booleans.contains(String(key.dropFirst(3))))
        }.sorted()
        guard unknown.isEmpty else {
            throw AexusCLIError.usage("Unsupported browser option(s): \(unknown.map { "--" + $0 }.joined(separator: ", ")).")
        }
        for key in ["query", "out", "wait"] {
            guard !cmd.boolFlags.contains(key), (cmd.flags[key]?.count ?? 0) <= 1 else {
                throw AexusCLIError.usage("--\(key) requires one value.")
            }
        }
    }
}
