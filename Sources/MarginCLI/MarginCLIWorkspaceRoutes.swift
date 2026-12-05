import Foundation
import MarginCore

/// Explicit workspace navigation. UI commands require acknowledgement from the
/// running owner; the database alone cannot establish the visible route or tabs.
enum MarginCLIWorkspaceRoutes {
    static func run(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let command = cmd.positional(1)?.lowercased() ?? "status"
        let isRouteCommand = command == "route"
        let operation = isRouteCommand ? (cmd.positional(2)?.lowercased() ?? "status") : command
        let targetIndex = isRouteCommand ? 3 : 2

        switch operation {
        case "status", "ping", "reader-tabs", "tabs":
            guard cmd.positionals.count <= targetIndex else {
                throw MarginCLIError.usage("Usage: aexus-margin ui \(command) [--json]")
            }
            let request = IPCRequest(action: .status)
            if let response = MarginIPCClient.send(request, socketPath: socketPath) {
                if response.ok && isRouteCommand && response.activeRoute == nil {
                    throw MarginCLIError.executionFailed("The running app did not report its active workspace route.")
                }
                if response.ok && (operation == "reader-tabs" || operation == "tabs") && response.openReaderDocumentIDs == nil {
                    throw MarginCLIError.executionFailed("The running app did not report its open reader tabs.")
                }
                try emit(response, socketPath: socketPath, fmt: fmt)
                return
            }
            if isRouteCommand || operation == "reader-tabs" || operation == "tabs" {
                throw MarginCLIError.ipcUnavailable("No live workspace at \(socketPath); its route and reader tabs are unknown.")
            }
            // Persisted preferences are useful offline. Never label an arbitrary
            // first database record as an active document or active study set.
            let response = IPCResponse(
                id: request.id,
                ok: true,
                message: "GUI offline; no active route is known. Reporting persisted theme only.",
                activeTheme: db.getSetting(forKey: "theme_preset") ?? ThemePreset.lightWhite.rawValue,
                pid: 0
            )
            try emit(response, socketPath: socketPath, fmt: fmt)

        case "library", "home", "close-studyset":
            let defaultSection = operation == "close-studyset" ? "studySets" : "documents"
            let rawSection = cmd.positional(targetIndex) ?? cmd.flag("section", "mode", "tab") ?? defaultSection
            let section = try librarySection(rawSection)
            try navigate(
                IPCRequest(action: .setWorkspaceMode, workspaceMode: section),
                socketPath: socketPath, fmt: fmt
            )

        case "open-doc", "open-document", "document-reader", "reader", "document":
            let rawID = try cmd.requireID(at: targetIndex, flags: ["doc", "document", "id"], label: "doc-id")
            let document = try resolveDocument(rawID, in: db)
            try navigate(
                IPCRequest(action: .openDocument, documentID: document.id, pageIndex: try pageIndex(cmd)),
                socketPath: socketPath, fmt: fmt
            )

        case "open-studyset", "study-set", "studyset", "study":
            let rawID = try cmd.requireID(at: targetIndex, flags: ["studyset", "studyset-id", "id"], label: "studyset-id")
            let studySet = try resolveStudySet(rawID, in: db)
            try navigate(
                IPCRequest(action: .openStudySet, studySetID: studySet.id),
                socketPath: socketPath, fmt: fmt
            )

        case "open-review", "open-review-deck", "review-deck", "review":
            let rawID = try cmd.requireID(at: targetIndex, flags: ["studyset", "deck-id", "id"], label: "deck-id")
            let studySet = try resolveStudySet(rawID, in: db)
            try navigate(
                IPCRequest(action: .openReviewDeck, studySetID: studySet.id),
                socketPath: socketPath, fmt: fmt
            )

        case "select-reader-doc", "select-reader-document", "close-reader-doc", "close-reader-document":
            let rawID = try cmd.requireID(at: targetIndex, flags: ["doc", "document", "id"], label: "doc-id")
            let document = try resolveDocument(rawID, in: db)
            let action: IPCAction = operation.hasPrefix("close-") ? .closeReaderDocument : .selectReaderDocument
            try navigate(
                IPCRequest(action: action, documentID: document.id),
                socketPath: socketPath, fmt: fmt
            )

        case "open":
            let explicitDocument = cmd.flag("doc", "document")
            let explicitStudySet = cmd.flag("studyset", "studyset-id")
            let explicitReview = cmd.flag("review", "deck", "deck-id")
            let explicitCount = [explicitDocument, explicitStudySet, explicitReview].compactMap { $0 }.count
            guard explicitCount <= 1 else {
                throw MarginCLIError.usage("Choose one route: ui open-doc <id>, ui open-studyset <id>, or ui open-review <deck-id>.")
            }
            let rawID = try cmd.requireID(at: targetIndex, flags: ["review", "deck", "deck-id", "studyset", "studyset-id", "doc", "document", "id"], label: "item-id")
            if explicitReview != nil {
                let studySet = try resolveStudySet(rawID, in: db)
                try navigate(IPCRequest(action: .openReviewDeck, studySetID: studySet.id), socketPath: socketPath, fmt: fmt)
            } else if explicitDocument != nil {
                let document = try resolveDocument(rawID, in: db)
                try navigate(
                    IPCRequest(action: .openDocument, documentID: document.id, pageIndex: try pageIndex(cmd)),
                    socketPath: socketPath, fmt: fmt
                )
            } else if explicitStudySet != nil {
                let studySet = try resolveStudySet(rawID, in: db)
                try navigate(IPCRequest(action: .openStudySet, studySetID: studySet.id), socketPath: socketPath, fmt: fmt)
            } else {
                let studySet: StudySet? = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: rawID, in: db).flatMap { $0.isTrashed ? nil : $0 }
                let document: MarginDocument? = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: rawID, in: db).flatMap { $0.isTrashed ? nil : $0 }
                guard studySet == nil || document == nil else {
                    throw MarginCLIError.invalidInput("'\(rawID)' matches both a document and a study set. Use ui open-doc or ui open-studyset.")
                }
                if let studySet {
                    try navigate(IPCRequest(action: .openStudySet, studySetID: studySet.id), socketPath: socketPath, fmt: fmt)
                } else if let document {
                    try navigate(
                        IPCRequest(action: .openDocument, documentID: document.id, pageIndex: try pageIndex(cmd)),
                        socketPath: socketPath, fmt: fmt
                    )
                } else {
                    throw MarginCLIError.notFound("Document or StudySet '\(rawID)' not found.")
                }
            }

        default:
            throw MarginCLIError.usage("Usage: ui route [library <documents|studySets|review> | document-reader <doc-id> | study-set <studyset-id> | review-deck <deck-id>]")
        }
    }

    static func openReviewDeck(
        studySetID: String?,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter
    ) throws {
        let targetID: String
        if let studySetID {
            targetID = studySetID
        } else {
            guard let live = MarginIPCClient.send(IPCRequest(action: .status), socketPath: socketPath), live.ok else {
                throw MarginCLIError.ipcUnavailable("A live workspace or an explicit --studyset is required to choose a review deck.")
            }
            switch live.activeRoute {
            case .studySet(let id)?, .reviewDeck(let id)?:
                targetID = id
            default:
                throw MarginCLIError.usage("Choose a deck with ui open-review <deck-id> or --studyset <id>.")
            }
        }
        let studySet = try resolveStudySet(targetID, in: db)
        try navigate(
            IPCRequest(action: .openReviewDeck, studySetID: studySet.id),
            socketPath: socketPath, fmt: fmt
        )
    }

    static func navigate(_ request: IPCRequest, socketPath: String, fmt: MarginCLIFormatter) throws {
        guard let response = MarginIPCClient.send(request, socketPath: socketPath) else {
            throw MarginCLIError.ipcUnavailable("No GUI acknowledgement at \(socketPath). Navigation was not queued or confirmed.")
        }
        if response.ok && response.activeRoute == nil {
            throw MarginCLIError.executionFailed("The running app acknowledged the request but did not report its active workspace route.")
        }
        try emit(response, socketPath: socketPath, fmt: fmt)
    }

    private static func emit(_ response: IPCResponse, socketPath: String, fmt: MarginCLIFormatter) throws {
        try MarginCLICommandsReviewExportUI.emitIPCResponse(response, socketPath: socketPath, fmt: fmt)
    }

    private static func resolveDocument(_ rawID: String, in db: MarginDatabase) throws -> MarginDocument {
        guard let document = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: rawID, in: db), !document.isTrashed else {
            throw MarginCLIError.notFound("Document '\(rawID)' not found.")
        }
        return document
    }

    private static func resolveStudySet(_ rawID: String, in db: MarginDatabase) throws -> StudySet {
        guard let studySet = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: rawID, in: db), !studySet.isTrashed else {
            throw MarginCLIError.notFound("StudySet '\(rawID)' not found.")
        }
        return studySet
    }

    private static func librarySection(_ rawValue: String) throws -> WorkspaceMode {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "documents", "document", "docs", "文档": return .documents
        case "studysets", "studyset", "study-sets", "mindmap", "mindmaps", "脑图", "学习集": return .studySets
        case "review", "cards", "flashcards", "复习": return .review
        default:
            throw MarginCLIError.invalidInput("Unknown library section '\(rawValue)'. Expected documents | studySets | review.")
        }
    }

    static func pageIndex(_ cmd: MarginCLIParsedCommand) throws -> Int? {
        guard let rawValue = cmd.flag("page", "p") else {
            if cmd.hasFlag("page", "p") {
                throw MarginCLIError.usage("--page requires a zero-based page index.")
            }
            return nil
        }
        guard let index = Int(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)), index >= 0 else {
            throw MarginCLIError.invalidInput("Invalid page index '\(rawValue)'; expected a nonnegative integer.")
        }
        return index
    }
}
