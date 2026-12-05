import Foundation
import MarginCore

/// Full-stack live-app inspection, automation, and linkage verification commands (`app` and `ui` aliases).
public enum MarginCLILiveAppCommand {
    public static func sendLiveCommand(
        _ command: String,
        args: [String: String] = [:],
        studySetID: String? = nil,
        documentID: String? = nil,
        nodeID: String? = nil,
        excerptID: String? = nil,
        pageIndex: Int? = nil,
        highlightRect: CodableRect? = nil,
        socketPath: String,
        timeoutMs: Int = 5000
    ) -> IPCResponse? {
        let req = IPCRequest(
            action: .setPresentation,
            studySetID: studySetID,
            documentID: documentID,
            nodeID: nodeID,
            excerptID: excerptID,
            pageIndex: pageIndex,
            highlightRect: highlightRect,
            liveCommand: command,
            liveArgs: args.isEmpty ? nil : args
        )
        return MarginIPCClient.send(req, socketPath: socketPath, timeoutMs: timeoutMs)
    }

    public static func runApp(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "status"
        switch sub {
        case "status", "ping", "open", "open-doc", "open-studyset", "open-review",
             "library", "route", "tabs", "reader-tabs", "select-reader-doc", "close-reader-doc",
             "jump-pdf", "jump", "goto", "focus-node", "focus", "mode", "theme", "set-theme",
             "split", "search", "reload", "presentations", "present", "dismiss":
            try MarginCLICommandsReviewExportUI.runUI(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "screenshot", "capture":
            try runScreenshot(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "list-controls", "controls":
            try runListControls(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "click":
            try runClick(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "inspect", "telemetry":
            try runInspect(socketPath: socketPath, fmt: fmt)

        case "cursor":
            try runCursor(socketPath: socketPath, fmt: fmt)

        case "viewport":
            try runViewport(socketPath: socketPath, fmt: fmt)

        case "scroll":
            try runScroll(cmd: cmd, socketPath: socketPath, fmt: fmt)

        case "highlight", "excerpt-create":
            try runLiveHighlight(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "recolor", "excerpt-recolor":
            try runLiveRecolor(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "delete-highlight", "excerpt-delete":
            try runLiveDeleteHighlight(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        case "undo":
            try MarginCLIUndoCommand.runUndo(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt, forceLive: true)

        case "redo":
            try MarginCLIUndoCommand.runRedo(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt, forceLive: true)

        case "undo-status", "history":
            try MarginCLIUndoCommand.runUndoStatus(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt, forceLive: true)

        case "verify-linkage", "linkage":
            try runVerifyLinkage(cmd: cmd, db: db, socketPath: socketPath, fmt: fmt)

        default:
            throw MarginCLIError.usage(
                "Unknown 'app' subcommand '\(sub)'. Expected: status | ping | open | screenshot | list-controls | click | inspect | cursor | viewport | scroll | highlight | recolor | delete-highlight | undo | redo | undo-status | verify-linkage"
            )
        }
    }

    public static func runListControls(
        cmd: MarginCLIParsedCommand,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        var args: [String: String] = [:]
        if let filter = cmd.flag("filter", "query", "q") ?? cmd.positional(2),
           !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args["filter"] = filter
        }
        guard let resp = sendLiveCommand("list-controls", args: args, socketPath: socketPath, timeoutMs: 8000) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to list controls.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runClick(
        cmd: MarginCLIParsedCommand,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        var args: [String: String] = [:]
        if let targetID = cmd.flag("id", "control") ?? cmd.positional(2),
           !targetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args["id"] = targetID
        }
        if let rawX = cmd.flag("x") {
            guard let x = Double(rawX), x.isFinite else {
                throw MarginCLIError.invalidInput("Invalid --x '\(rawX)'; expected finite coordinate.")
            }
            args["x"] = String(x)
        }
        if let rawY = cmd.flag("y") {
            guard let y = Double(rawY), y.isFinite else {
                throw MarginCLIError.invalidInput("Invalid --y '\(rawY)'; expected finite coordinate.")
            }
            args["y"] = String(y)
        }
        guard args["id"] != nil || (args["x"] != nil && args["y"] != nil) else {
            throw MarginCLIError.usage("Usage: aexus-margin app click --id <accessibilityID> | --x <x> --y <y> [--json]")
        }
        guard let resp = sendLiveCommand("click", args: args, socketPath: socketPath, timeoutMs: 8000) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to dispatch click.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runScreenshot(
        cmd: MarginCLIParsedCommand,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        guard let rawOut = cmd.flag("out", "output", "o") ?? cmd.positional(2),
              !rawOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin app screenshot <output.png> [--json]")
        }
        let expanded = MarginCLIPaths.expand(rawOut)
        guard let resp = sendLiveCommand("screenshot", args: ["outputPath": expanded], socketPath: socketPath, timeoutMs: 8000) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) for live window screenshot.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runInspect(socketPath: String, fmt: MarginCLIFormatter) throws {
        guard let resp = sendLiveCommand("inspect", socketPath: socketPath) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to inspect.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runCursor(socketPath: String, fmt: MarginCLIFormatter) throws {
        guard let resp = sendLiveCommand("cursor", socketPath: socketPath) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to inspect cursor.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runViewport(socketPath: String, fmt: MarginCLIFormatter) throws {
        guard let resp = sendLiveCommand("viewport", socketPath: socketPath) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to inspect viewport.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runScroll(
        cmd: MarginCLIParsedCommand,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        var args: [String: String] = [:]
        var pageIndex: Int? = nil

        if let deltaStr = cmd.flag("delta", "dy") {
            guard let d = Double(deltaStr), d.isFinite else {
                throw MarginCLIError.invalidInput("Invalid --delta '\(deltaStr)'; expected finite number.")
            }
            args["deltaY"] = String(d)
        }
        if let fracStr = cmd.flag("fraction", "progress") {
            let isPct = fracStr.hasSuffix("%")
            let numStr = isPct ? String(fracStr.dropLast()) : fracStr
            guard let n = Double(numStr), n.isFinite else {
                throw MarginCLIError.invalidInput("Invalid --fraction '\(fracStr)'.")
            }
            let f = isPct ? n / 100.0 : n
            guard (0...1).contains(f) else {
                throw MarginCLIError.invalidInput("--fraction must be in 0...1 (or 0%...100%).")
            }
            args["fraction"] = String(f)
        }
        if let pageStr = cmd.flag("page", "p") {
            guard let p = Int(pageStr), p >= 0 else {
                throw MarginCLIError.invalidInput("Invalid --page '\(pageStr)'; expected nonnegative integer.")
            }
            pageIndex = p
            args["page"] = String(p)
        }
        if let chapStr = cmd.flag("chapter", "section") {
            guard let c = Int(chapStr), c >= 0 else {
                throw MarginCLIError.invalidInput("Invalid --chapter '\(chapStr)'; expected nonnegative integer.")
            }
            args["chapter"] = String(c)
        }
        if let dir = cmd.positional(2)?.lowercased(),
           ["down", "up", "next", "prev", "previous", "top", "bottom", "first", "last"].contains(dir) {
            args["direction"] = dir
        }

        guard !args.isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin app scroll <down|up|top|bottom> | --delta <points> | --fraction <0..1> | --page <n> | --chapter <n>")
        }
        guard let resp = sendLiveCommand("scroll", args: args, pageIndex: pageIndex, socketPath: socketPath) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to scroll.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runLiveHighlight(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let text = try cmd.resolveText(inlineFlags: ["text", "content", "quote"], allowPipedStdin: true)
            ?? cmd.positional(2)
            ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin app highlight --text <quote> [--doc <id>] [--page <n>] [--color <0..15>] [--rect x,y,w,h]")
        }
        var docID: String? = nil
        if let rawDoc = cmd.flag("doc", "document", "d"), !rawDoc.isEmpty {
            guard let resolved = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: rawDoc, in: db), !resolved.isTrashed else {
                throw MarginCLIError.notFound("Document '\(rawDoc)' not found.")
            }
            docID = resolved.id
        }
        let pageIndex = cmd.intFlag("page", "p")
        let rect = try cmd.codableRectFlag("rect", "bounds")
        var args: [String: String] = ["text": text]
        if let rawColor = cmd.flag("color", "c") {
            guard let idx = MarginCLISyncBridge.parseColorIndex(rawColor) else {
                throw MarginCLIError.invalidInput("Invalid color '\(rawColor)'. Expected 0..15 or swatch name.")
            }
            args["color"] = String(idx)
        }
        if let rawAutoAdd = cmd.flag("auto-add") {
            switch rawAutoAdd.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes", "on": args["autoAdd"] = "true"
            case "false", "0", "no", "off": args["autoAdd"] = "false"
            default:
                throw MarginCLIError.invalidInput("Invalid --auto-add '\(rawAutoAdd)'. Expected on | off | true | false | 1 | 0 | yes | no.")
            }
        } else if let autoAdd = cmd.boolValue("auto-add") {
            args["autoAdd"] = autoAdd ? "true" : "false"
        }
        guard let resp = sendLiveCommand(
            "highlight",
            args: args,
            documentID: docID,
            pageIndex: pageIndex,
            highlightRect: rect,
            socketPath: socketPath
        ) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to create live highlight.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runLiveRecolor(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let rawID = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id")
        guard let excerpt = MarginCLICommandsDocAndExcerpt.resolveExcerpt(idOrPrefix: rawID, studySetID: nil, in: db) else {
            throw MarginCLIError.notFound("Excerpt '\(rawID)' not found.")
        }
        guard let rawColor = cmd.flag("color", "c") ?? cmd.positional(3),
              let colorIdx = MarginCLISyncBridge.parseColorIndex(rawColor) else {
            throw MarginCLIError.usage("Usage: aexus-margin app recolor <excerpt-id> <0..15>")
        }
        guard let resp = sendLiveCommand(
            "excerpt-recolor",
            args: ["color": String(colorIdx)],
            excerptID: excerpt.id,
            socketPath: socketPath
        ) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to recolor highlight.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runLiveDeleteHighlight(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let rawID = try cmd.requireID(at: 2, flags: ["excerpt", "id"], label: "excerpt-id")
        guard let excerpt = MarginCLICommandsDocAndExcerpt.resolveExcerpt(idOrPrefix: rawID, studySetID: nil, in: db) else {
            throw MarginCLIError.notFound("Excerpt '\(rawID)' not found.")
        }
        guard let resp = sendLiveCommand(
            "excerpt-delete",
            excerptID: excerpt.id,
            socketPath: socketPath
        ) else {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to delete highlight.")
        }
        try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
    }

    public static func runVerifyLinkage(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        let offlineOnly = cmd.boolValue("offline") ?? false
        let liveResp: IPCResponse? = offlineOnly ? nil : sendLiveCommand("verify-linkage", socketPath: socketPath)

        let targetSSID = explicitSS ?? liveResp?.activeStudySetID
        guard let ssID = targetSSID, let studySet = db.getStudySet(id: ssID), !studySet.isTrashed else {
            throw MarginCLIError.notFound("No active or specified StudySet found to verify linkage. Pass --studyset <id>.")
        }

        var brokenExcerptLinks: [String] = []
        var brokenNodeLinks: [String] = []
        var colorMismatches: [String] = []
        var asymmetryIssues: [String] = []
        let excerpts = db.listExcerpts(studySetID: ssID)
        let nodes = db.listNodes(studySetID: ssID)
        let nodeMap = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let excerptMap = Dictionary(uniqueKeysWithValues: excerpts.map { ($0.id, $0) })
        let totalExcerpts = excerpts.count
        let totalNodes = nodes.count
        var linkedExcerpts = 0
        var linkedNodes = 0

        for ex in excerpts {
            if let nid = ex.linkedNodeID {
                linkedExcerpts += 1
                if let node = nodeMap[nid] {
                    if node.excerptID != ex.id && !node.mergedExcerptIDs.contains(ex.id) {
                        asymmetryIssues.append("excerpt \(ex.id) links to node \(nid), but node does not reference excerpt")
                    }
                    if node.colorIndex != ex.colorIndex {
                        colorMismatches.append("\(ex.id)<->\(nid)(ex=\(ex.colorIndex),node=\(node.colorIndex))")
                    }
                } else {
                    brokenExcerptLinks.append("\(ex.id)->missing:\(nid)")
                }
            }
        }
        for node in nodes {
            var hasAnyExcerpt = false
            if let eid = node.excerptID {
                hasAnyExcerpt = true
                if let ex = excerptMap[eid] {
                    if ex.linkedNodeID != node.id {
                        asymmetryIssues.append("node \(node.id) excerptID=\(eid) does not link back (linkedNodeID=\(ex.linkedNodeID ?? "nil"))")
                    }
                } else {
                    brokenNodeLinks.append("\(node.id)->missing:\(eid)")
                }
            }
            for mexID in node.mergedExcerptIDs {
                hasAnyExcerpt = true
                if mexID == node.excerptID {
                    asymmetryIssues.append("node \(node.id) duplicates primary excerptID \(mexID) in mergedExcerptIDs")
                }
                if let mex = excerptMap[mexID] {
                    if mex.linkedNodeID != node.id {
                        asymmetryIssues.append("node \(node.id) mergedExcerptID=\(mexID) does not link back (linkedNodeID=\(mex.linkedNodeID ?? "nil"))")
                    }
                    if mex.colorIndex != node.colorIndex {
                        let tag = "\(mexID)<->\(node.id)(ex=\(mex.colorIndex),node=\(node.colorIndex))"
                        if !colorMismatches.contains(tag) { colorMismatches.append(tag) }
                    }
                } else {
                    brokenNodeLinks.append("\(node.id)->missingMerged:\(mexID)")
                }
            }
            if hasAnyExcerpt { linkedNodes += 1 }
        }

        struct LinkageVerificationPayload: Codable {
            let ok: Bool
            let liveConnected: Bool
            let studySetID: String
            let totalExcerpts: Int
            let linkedExcerpts: Int
            let totalNodes: Int
            let linkedNodes: Int
            let brokenExcerptLinks: [String]
            let brokenNodeLinks: [String]
            let colorMismatches: [String]
            let asymmetryIssues: [String]
            let liveLinkage: LiveLinkageTelemetry?
            let liveViewport: LiveViewportTelemetry?
        }

        let totalDefects = brokenExcerptLinks.count + brokenNodeLinks.count + colorMismatches.count + asymmetryIssues.count
        let healthy = totalDefects == 0
        let payload = LinkageVerificationPayload(
            ok: healthy,
            liveConnected: liveResp != nil,
            studySetID: ssID,
            totalExcerpts: totalExcerpts,
            linkedExcerpts: linkedExcerpts,
            totalNodes: totalNodes,
            linkedNodes: linkedNodes,
            brokenExcerptLinks: brokenExcerptLinks,
            brokenNodeLinks: brokenNodeLinks,
            colorMismatches: colorMismatches,
            asymmetryIssues: asymmetryIssues,
            liveLinkage: liveResp?.liveInspection?.linkage,
            liveViewport: liveResp?.liveInspection?.viewport
        )
        try fmt.emitObject(
            payload,
            quietId: healthy ? "ok" : "broken",
            title: "MindMap <-> Document Linkage Verification",
            fields: [
                ("Status", healthy ? "HEALTHY" : "DEFECTS DETECTED (\(totalDefects))"),
                ("Live GUI", liveResp != nil ? "Connected (PID \(liveResp!.pid))" : "Offline (DB verification)"),
                ("StudySet", ssID),
                ("Excerpts", "\(linkedExcerpts)/\(totalExcerpts) linked"),
                ("Nodes", "\(linkedNodes)/\(totalNodes) linked"),
                ("Broken Links", "\(brokenExcerptLinks.count + brokenNodeLinks.count)"),
                ("Asymmetry Issues", "\(asymmetryIssues.count)"),
                ("Color Mismatches", "\(colorMismatches.count)"),
                ("Live Focused Node", liveResp?.liveInspection?.linkage?.focusedNodeID ?? "—"),
                ("Live Last Pulse", liveResp?.liveInspection?.linkage?.lastPulseJumpDocumentID.map { "\($0) P.\((liveResp?.liveInspection?.linkage?.lastPulseJumpPageIndex ?? 0) + 1)" } ?? "—")
            ]
        )
        if !healthy {
            throw MarginCLIError.executionFailed(
                "Linkage verification failed: \(brokenExcerptLinks.count + brokenNodeLinks.count) broken link(s), \(asymmetryIssues.count) asymmetry issue(s), \(colorMismatches.count) color mismatch(es)."
            )
        }
    }
}
