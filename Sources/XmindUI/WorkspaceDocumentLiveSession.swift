import Foundation
import AppKit
import Combine
import XmindCore

/// The real app and the never-shown document host use this same dispatcher.
/// A request resolves the current document once; no startup store is retained.
@MainActor
public final class WorkspaceDocumentLiveSession {
    private let documents: WorkspaceDocuments
    private let gesture: (([String], MindStore) throws -> Void)?
    private let capture: ((URL) throws -> Void)?
    private var handlingRequest = false

    @MainActor private final class ReportedError {
        var message: String?
    }

    public init(
        documents: WorkspaceDocuments,
        gesture: (([String], MindStore) throws -> Void)? = nil,
        capture: ((URL) throws -> Void)? = nil
    ) {
        self.documents = documents
        self.gesture = gesture
        self.capture = capture
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "AexusXmind.DocumentLiveCommand", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func requireArity(_ args: [String], _ counts: Set<Int>, _ usage: String) throws {
        guard counts.contains(args.count) else {
            throw failure("Invalid arguments. Usage: live " + usage)
        }
    }

    private func pathURL(_ path: String) throws -> URL {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw failure("Path required")
        }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    private func modelSession(_ store: MindStore) -> LiveWorkspaceSession {
        LiveWorkspaceSession(
            store: store,
            action: { [weak documents = self.documents] action in documents?.routeAction(action) },
            gesture: gesture,
            capture: capture,
            mutationPreflight: { [weak documents = self.documents] in
                func failure(_ message: String) -> NSError {
                    NSError(domain: "AexusXmind.DocumentLiveCommand", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: message])
                }
                guard let documents,
                      let documentID = documents.documents.first(where: { $0.store === store })?.id else {
                    throw failure("This document is no longer open.")
                }
                if documents.isHome {
                    // A retained document has no mounted draft. Never borrow
                    // Home's search field or disturb its marked composition.
                    guard documents.lastActiveStore === store, store.editingID == nil else {
                        throw failure("Resume the document and finish its topic edit before changing it.")
                    }
                    return
                }
                guard documents.activeID == documentID, documents.activeStore === store,
                      let window = documents.hostWindow,
                      WorkspaceTransientObserver.NativeView.isAttached(in: window, store: store) else {
                    throw failure("The active document workspace changed. Retry the command.")
                }
                guard window.attachedSheet == nil, window.sheetParent == nil,
                      NSApp?.modalWindow == nil else {
                    throw failure("Finish or cancel the current dialog before changing the document.")
                }
                try WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                    try WorkspaceInputCommit.commit(in: window, store: store)
                }
                // Native blur can drain the run loop. Reject the old command
                // if its document detached while its draft was being committed.
                guard documents.activeID == documentID, documents.activeStore === store,
                      documents.hostWindow === window,
                      WorkspaceTransientObserver.NativeView.isAttached(in: window, store: store) else {
                    throw failure("The active document changed while committing input. Retry the command.")
                }
            }
        )
    }

    /// Observe newly reported errors without clearing an unrelated existing alert.
    /// Published values are delivered synchronously by the MainActor controller.
    private func capturingReportedErrors<Result>(_ operation: () throws -> Result) throws -> Result {
        let reported = ReportedError()
        let observation = documents.$errorDescription.dropFirst().sink { value in
            if let value { reported.message = value }
        }
        defer { observation.cancel() }
        let result = try operation()
        if let message = reported.message { throw failure(message) }
        return result
    }

    private func requestsNativeClose(_ args: [String]) -> Bool {
        guard args.count == 4, args[0] == "gesture", args[1] == "key",
              args[2].lowercased() == "w" else { return false }
        let modifiers = args[3].lowercased().split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0 != "double" }
        return !modifiers.isEmpty && modifiers.allSatisfy { $0 == "cmd" || $0 == "command" }
    }

    private func status(_ message: String = "OK") -> LiveResponse {
        let store = documents.activeStore ?? documents.lastActiveStore ?? documents.commandStore
        var response = modelSession(store).handle(LiveRequest(["status"]))
        response.message = message
        if documents.isHome { response.mode = "templates" }
        return response
    }

    /// This path is only called after the complete UI command has been validated.
    /// Mode requests resume the retained native host before posting the action.
    private func performEditorAction(_ action: String, expectedMode: String? = nil) throws {
        guard let window = documents.hostWindow, documents.nativeContentUpdate != nil else {
            throw failure("The document workspace is not attached to a window.")
        }
        if documents.isHome {
            guard documents.lastActiveStore != nil else {
                throw failure("No open document. Use live new, open, template or showcase first.")
            }
            try documents.resumeDocument()
        }
        guard let store = documents.activeStore, documents.hostWindow === window else {
            throw failure("The active document workspace changed. Retry the command.")
        }
        documents.refreshNativeContent()

        // Closing a template sheet must be allowed to dismiss that very sheet.
        if action != "close-templates" {
            guard window.attachedSheet == nil, window.sheetParent == nil,
                  NSApp?.modalWindow == nil else {
                throw failure("Finish or cancel the current dialog before changing the workspace.")
            }
        }
        // Match the editor's commit policy: closing a popover and toggling the
        // minimap do not end an unrelated text edit or an IME composition.
        if !["close-templates", "close-insert", "minimap"].contains(action) {
            try WorkspaceInputCommit.commit(in: window, store: store)
        }
        guard documents.activeStore === store else {
            throw failure("The active document changed while committing its editor. Retry the command.")
        }
        try capturingReportedErrors { documents.routeAction(action) }
        if let expectedMode, store.workspaceMode != expectedMode {
            throw failure("The workspace could not enter " + expectedMode + " mode.")
        }
    }

    public func handle(_ request: LiveRequest) -> LiveResponse {
        let args = request.args
        guard let command = args.first else {
            return .init(ok: false, message: "Missing command")
        }
        let readOnly = ["ping", "status", "snapshot"].contains(command)
        if !readOnly, handlingRequest || documents.isPerformingDocumentOperation {
            return .init(ok: false, message: "A document operation is already in progress. Retry after it finishes.")
        }
        let wasHandlingRequest = handlingRequest
        handlingRequest = true
        defer { handlingRequest = wasHandlingRequest }

        do {
            switch command {
            case "home", "show-home":
                try requireArity(args, [1], command + " (no positional arguments)")
                try documents.showHome()
                return status()

            case "templates":
                try requireArity(args, [1], "templates (no positional arguments)")
                try documents.showHome(section: "templates")
                return status()

            case "close-templates":
                try requireArity(args, [1], "close-templates (no positional arguments)")
                // An empty Home has no editor to resume, and remains usable.
                if documents.isHome, documents.lastActiveStore == nil {
                    return status("No document to resume")
                }
                try performEditorAction("close-templates")
                return status()

            case "close-document":
                try requireArity(args, [1], "close-document (no positional arguments)")
                guard let id = documents.activeID else {
                    throw failure("No active document. Home remains open.")
                }
                guard try documents.close(id) else {
                    var response = status("Document close canceled")
                    response.ok = false
                    return response
                }
                return status()

            case "next-document", "previous-document":
                try requireArity(args, [1], command + " (no positional arguments)")
                guard !documents.documents.isEmpty else { throw failure("No open document") }
                try documents.stepDocument(command == "next-document" ? 1 : -1)
                return status()

            case "resume-document":
                try requireArity(args, [1], "resume-document (no positional arguments)")
                guard documents.lastActiveStore != nil else { throw failure("No document to resume") }
                try documents.resumeDocument()
                return status()

            case "open":
                try requireArity(args, [2], "open PATH")
                let url = try pathURL(args[1])
                _ = try documents.open(url)
                return status()

            case "save":
                try requireArity(args, [1, 2], "save [PATH]")
                // Validate an explicit path before committing any active field.
                let explicitURL = args.count == 2 ? try pathURL(args[1]) : nil
                guard let document = documents.activeDocument ?? documents.lastActiveDocument else {
                    throw failure("No open document. Use live new, open, template or showcase first.")
                }
                guard let destination = explicitURL ?? document.store.fileURL else {
                    // A CLI request never opens a save panel for a missing path.
                    throw failure("Path required")
                }
                guard try documents.save(document.id, to: destination) else {
                    var response = status("Save canceled")
                    response.ok = false
                    return response
                }
                return status()

            case "new", "template", "showcase":
                // Existing argument validation runs against an unregistered store.
                // A rejected command cannot clear or replace an existing document.
                let staged = MindStore(workbook: Workbook())
                let response = LiveWorkspaceSession(store: staged, action: { _ in }).handle(request)
                guard response.ok else { return response }
                if command == "new", args.count == 2 {
                    staged.createTemplate(staged.workbook)
                }
                _ = try documents.adopt(staged)
                return status(response.message)

            case "view", "set-view":
                try requireArity(args, [2], command + " MODE")
                let mode = args[1]
                guard ["map", "outline", "pitch", "zen", "tasks"].contains(mode) else {
                    throw failure("Expected map, outline, pitch, zen or tasks")
                }
                // Do not force store.workspaceMode after a failed UI action.
                // The production Workspace is the only owner of its visible mode.
                try performEditorAction("show-" + mode, expectedMode: mode)
                return status()

            case "find":
                try requireArity(args, [1], "find (no positional arguments)")
                if documents.isHome {
                    _ = documents.perform("find")
                } else {
                    try performEditorAction("find")
                }
                return status()

            case "outline", "pitch", "zen", "inspector", "close-mode", "tasks",
                 "details", "marker", "insert", "close-insert", "minimap":
                try requireArity(args, [1], command + " (no positional arguments)")
                let expectedMode = ["pitch", "zen"].contains(command) ? command : nil
                try performEditorAction(command, expectedMode: expectedMode)
                return status()

            case "gesture":
                let store = documents.activeStore ?? documents.lastActiveStore ?? documents.commandStore
                let closing = requestsNativeClose(args)
                let previousID = documents.activeID
                let previousIDs = documents.documents.map(\.id)
                if closing, let window = documents.hostWindow,
                   let editor = WorkspaceInputCommit.activeTextEditor(in: window, store: documents.activeStore),
                   editor.hasMarkedText() {
                    // Inspect only: the native callback owns the active-window
                    // guard and the document controller commits the editor once.
                    throw failure("Finish the current text composition before closing the document.")
                }
                let response = try capturingReportedErrors {
                    modelSession(store).handle(request)
                }
                guard response.ok else { return response }
                var current = status(response.message)
                if closing {
                    let activeStillExists = previousID.map { id in
                        documents.documents.contains { $0.id == id }
                    } ?? false
                    let homeCloseCanceled = previousID == nil && !previousIDs.isEmpty
                        && documents.documents.map(\.id) == previousIDs
                    if activeStillExists || homeCloseCanceled {
                        current.ok = false
                        current.message = "Document close canceled"
                    }
                }
                // A native gesture may switch or close the original document.
                // Report the post-gesture active state, never the detached old store.
                return current

            default:
                // Explicit model operations remain valid for the last retained
                // document while Home is shown; read-only Home status stays useful.
                let current = documents.activeStore ?? documents.lastActiveStore
                if current == nil,
                   !["ping", "status", "snapshot", "capture", "gesture"].contains(command) {
                    throw failure("No open document. Use live new, open, template or showcase first.")
                }
                let store = current ?? documents.commandStore
                var response = modelSession(store).handle(request)
                if documents.isHome { response.mode = "templates" }
                return response
            }
        } catch {
            return .init(ok: false, message: error.localizedDescription)
        }
    }
}

/// Shared by the real App event monitor and hidden native responder replay.
/// The caller supplies the exact document host; no activation or global input occurs.
@MainActor
public enum WorkspaceDocumentKeyboardRouting {
    @discardableResult
    public static func performShortcut(
        _ event: NSEvent, in window: NSWindow, documents: WorkspaceDocuments
    ) -> Bool {
        guard event.type == .keyDown, documents.hostWindow === window else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if modifiers == [.command, .shift], key == "h",
           window.attachedSheet == nil, window.sheetParent == nil, NSApp?.modalWindow == nil {
            // Use the same document-preserving route as the permanent Home
            // control and File menu, even while an editor owns native focus.
            guard !event.isARepeat else { return true }
            _ = documents.perform("home")
            return true
        }
        if modifiers == .command, key == "w",
           window.attachedSheet == nil, window.sheetParent == nil, NSApp?.modalWindow == nil {
            // A held shortcut must not close successive tabs and then Home.
            guard !event.isARepeat else { return true }
            // Close the document directly; only Home requests a native window
            // close. This route does not depend on SwiftUI's current delegate.
            _ = documents.perform("close-document")
            return true
        }
        return WorkspaceKeyboardRouting.performShortcut(
            event, in: window, store: documents.activeStore ?? documents.commandStore
        )
    }
}
