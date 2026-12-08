import AppKit
import SwiftUI
import Foundation
import Darwin
import CoreFoundation
import CryptoKit
import QuartzCore
import MindMapCore
import MindMapCanvas
import MindMapUI

/// Real document-shell routes in the never-ordered production host. Aliases and
/// checkpoints observe WorkspaceDocuments; they never own another document model.
@MainActor enum UISnapshotDocumentActions {
    @MainActor final class ErrorCapture {
        var messages: [String] = []
        var storeIDs: Set<ObjectIdentifier> = []
    }

    @MainActor final class WindowEvents {
        var willCloseCount = 0
    }

    /// These probes never retain a document, workbook, canvas or hosting view.
    @MainActor final class Checkpoint {
        let documentID: UUID
        weak var store: MindStore?
        weak var canvas: MapCanvas?
        let workbook: Workbook
        let fileURL: URL?
        let dirty: Bool
        let revision: Int
        let savedRevision: Int
        let canUndo: Bool
        let canRedo: Bool
        let selection: Set<UUID>
        let sheetIndex: Int
        let zoom: Double
        let query: String
        let focusID: UUID?
        let fitRequest: Int
        let mode: String
        let editingID: UUID?
        let minimap: Bool
        let canvasMotion: [String: Double]

        init(document: WorkspaceDocument, canvas: MapCanvas?) {
            let store = document.store
            documentID = document.id
            self.store = store
            self.canvas = canvas
            workbook = store.workbook
            fileURL = store.fileURL
            dirty = store.isDirty
            revision = store.revision
            savedRevision = store.savedRevision
            canUndo = store.canUndo
            canRedo = store.canRedo
            selection = store.selection
            sheetIndex = store.sheetIndex
            zoom = store.zoom
            query = store.query
            focusID = store.focusID
            fitRequest = store.fitRequest
            mode = store.workspaceMode
            editingID = store.editingID
            minimap = store.showMinimap
            canvasMotion = canvas?.snapshotMotionState() ?? [:]
        }
    }

    static let fields: [String: Set<String>] = [
        "assert": [], "new": ["template"], "open": ["path"],
        "activate": ["document"], "home": ["section"], "resume": [],
        "close": ["document", "decision", "path"], "save": ["document", "path"],
        "save-as": ["document", "path"],
        "workspace": ["route"], "native": ["steps"], "responder": ["text", "key"],
        "ui-click": ["element", "document", "method", "releaseOutside"],
        "shortcut": ["key", "modifiers", "responderFallback", "repeat"],
        "window-close": ["method"], "live": ["args"],
        "lifecycle-soak": ["cycles", "warmup"],
        "motion-begin": [], "motion-end": [], "motion-sample": ["time", "path", "scale"]
    ]
    static let workspaceRoutes: Set<String> = [
        "map", "show-map", "outline", "show-outline", "pitch", "show-pitch",
        "zen", "show-zen", "tasks", "show-tasks", "close-mode", "marker", "markers",
        "inspector", "find", "insert", "details", "notes", "boundary-style", "boundary-details",
        "minimap", "zoom-in", "zoom-out", "zoom-reset", "focus", "fit",
        "child", "sibling", "undo", "redo", "escape", "dismiss-transient", "show-home", "home"
    ]
    static let expectationKeys: Set<String> = [
        "documentCount", "home", "active", "result", "failure",
        "routerHandled", "windowShouldClose", "liveOK", "liveMessage", "liveMode",
        "dirty", "canUndo", "canRedo", "editing", "minimap", "focused",
        "mode", "selectedTitle", "filePath", "sheetIndex", "topicCount", "zoom", "query",
        "visible", "absent", "missing", "preserved", "sameCanvas",
        "nativeChrome", "homeVisible", "homeHittable", "windowAlive"
    ]

    static func failure(_ message: String) -> NSError {
        NSError(domain: "AexusMind.DocumentActions", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func isBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func isInteger(_ value: Any) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue.isFinite && Int(exactly: number.doubleValue) != nil
    }

    static func isFiniteNumber(_ value: Any) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue.isFinite
    }

    static func validateExpectations(_ expected: [String: Any]) throws {
        guard Set(expected.keys).isSubset(of: expectationKeys) else {
            throw failure("Unknown document expectation key")
        }
        for (key, value) in expected {
            switch key {
            case "documentCount", "sheetIndex", "topicCount":
                guard isInteger(value) else { throw failure("Expected integer assertion: " + key) }
            case "home", "result", "failure", "routerHandled", "windowShouldClose", "liveOK",
                 "dirty", "canUndo", "canRedo", "editing", "minimap", "focused",
                 "nativeChrome", "homeVisible", "homeHittable", "windowAlive":
                guard isBoolean(value) else { throw failure("Expected Boolean assertion: " + key) }
            case "zoom":
                guard isFiniteNumber(value) else { throw failure("Expected finite numeric assertion: zoom") }
            case "mode", "selectedTitle", "filePath", "liveMessage", "liveMode", "query":
                guard value is String else { throw failure("Expected string assertion: " + key) }
            case "active", "sameCanvas":
                guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw failure("Expected nonempty reference assertion: " + key)
                }
                if key == "active", text == "active" {
                    throw failure("An active assertion requires an alias, UUID or none")
                }
            case "visible", "absent", "missing", "preserved":
                guard let names = value as? [String],
                      names.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    throw failure("Expected nonempty strings in assertion array: " + key)
                }
            default:
                throw failure("Unknown document expectation key: " + key)
            }
        }
    }

    static func validate(_ steps: [[String: Any]]) throws {
        guard !steps.isEmpty, steps.count <= 200 else {
            throw failure("Document replay requires 1...200 steps")
        }
        let common: Set<String> = ["action", "label", "expect", "remember", "checkpoint"]
        var aliases = Set<String>()
        for (index, step) in steps.enumerated() {
            do {
                guard let action = step["action"] as? String, let actionFields = fields[action] else {
                    throw failure("Unsupported document action")
                }
                guard Set(step.keys).isSubset(of: common.union(actionFields)) else {
                    throw failure("Unknown document action field")
                }
                for key in ["label", "remember", "checkpoint", "template", "document", "section",
                            "decision", "route", "path", "key", "method", "element"]
                    where step[key] != nil {
                    guard let text = step[key] as? String else {
                        throw failure("Expected string field: " + key)
                    }
                    if key != "label" && key != "template",
                       text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw failure("Expected nonempty string field: " + key)
                    }
                }
                if let alias = step["remember"] as? String {
                    guard alias != "active", alias != "none", UUID(uuidString: alias) == nil,
                          aliases.insert(alias).inserted else {
                        throw failure("Remembered document aliases must be unique and cannot be active, none or a UUID")
                    }
                }
                if let raw = step["expect"] {
                    guard let expected = raw as? [String: Any] else {
                        throw failure("Malformed document expectation")
                    }
                    try validateExpectations(expected)
                    if expected["result"] != nil, !["save", "save-as", "close"].contains(action) {
                        throw failure("A result assertion requires a save, save-as or close action")
                    }
                    if expected["routerHandled"] != nil, action != "shortcut" {
                        throw failure("A routerHandled assertion requires a shortcut action")
                    }
                    if !Set(expected.keys).intersection(["liveOK", "liveMessage", "liveMode"]).isEmpty,
                       action != "live" {
                        throw failure("Live response assertions require a live action")
                    }
                    if expected["windowShouldClose"] != nil,
                       action != "window-close" || step["method"] as? String != "delegate-decision" {
                        throw failure("A windowShouldClose assertion requires window-close delegate-decision")
                    }
                }
                switch action {
                case "assert":
                    // A checkpoint or remembered document is a real state capture.
                    // Native and other actions may carry an empty outer expectation
                    // while their own operation and nested assertions are validated.
                    let expected = step["expect"] as? [String: Any] ?? [:]
                    guard !expected.isEmpty || step["checkpoint"] != nil || step["remember"] != nil else {
                        throw failure("Empty document assertion")
                    }
                case "lifecycle-soak":
                    guard let rawCycles = step["cycles"], isInteger(rawCycles),
                          let cycles = (rawCycles as? NSNumber)?.intValue, (1...1_000).contains(cycles) else {
                        throw failure("lifecycle-soak requires cycles in 1...1000")
                    }
                    if let rawWarmup = step["warmup"] {
                        guard isInteger(rawWarmup), let warmup = (rawWarmup as? NSNumber)?.intValue,
                              warmup >= 0, warmup < cycles else {
                            throw failure("lifecycle-soak warmup must be in 0..<cycles")
                        }
                    }
                    let expected = step["expect"] as? [String: Any] ?? [:]
                    guard step["checkpoint"] == nil, step["remember"] == nil,
                          expected["failure"] as? Bool != true else {
                        throw failure("lifecycle-soak cannot retain checkpoints or accept an expected failure")
                    }
                case "motion-sample":
                    guard let raw = step["time"], isFiniteNumber(raw),
                          let time = (raw as? NSNumber)?.doubleValue, (0...60).contains(time),
                          step["path"] is String else { throw failure("motion-sample requires time 0...60 and path") }
                    if let rawScale = step["scale"] {
                        guard isInteger(rawScale), let scale = (rawScale as? NSNumber)?.intValue,
                              (1...3).contains(scale) else { throw failure("motion-sample scale must be 1...3") }
                    }
                case "open", "save", "save-as":
                    guard step["path"] is String else { throw failure(action + " requires path") }
                case "ui-click":
                    guard let element = step["element"] as? String else {
                        throw failure("ui-click requires a named element")
                    }
                    let controls: Set<String> = [
                        "documents.home", "documents.new", "documents.tab", "documents.activate", "documents.close",
                        "gallery.section.templates", "gallery.section.recent", "gallery.category.all",
                        "gallery.blank", "gallery.footer.blank", "gallery.create",
                        "toolbar.home", "pitch.close", "zen.close", "outline.close", "tasks.back",
                        "canvas.exit-focus", "canvas.focus", "canvas.fit",
                        "inspector.tab.style", "inspector.tab.map", "inspector.tab.skeleton"
                    ]
                    guard controls.contains(element) ||
                            (element.hasPrefix("gallery.card.") && !element.hasPrefix("gallery.card.preview.")) else {
                        throw failure("Unsupported nonmodal named control: " + element)
                    }
                    if ["documents.tab", "documents.activate", "documents.close"].contains(element) {
                        guard step["document"] is String else {
                            throw failure("A tab control requires a document alias or UUID")
                        }
                    } else if step["document"] != nil {
                        throw failure("A document reference is only valid for tab controls")
                    }
                    guard ["mouse", "accessibility"].contains(step["method"] as? String ?? "mouse") else {
                        throw failure("ui-click method must be mouse or accessibility")
                    }
                    if let releaseOutside = step["releaseOutside"] {
                        guard isBoolean(releaseOutside),
                              (step["method"] as? String ?? "mouse") == "mouse" else {
                            throw failure("releaseOutside requires a Boolean and mouse delivery")
                        }
                    }
                case "activate":
                    guard step["document"] is String else { throw failure("activate requires document") }
                case "home":
                    if let section = step["section"] as? String,
                       !["recent", "templates", "structures", "favorites"].contains(section) {
                        throw failure("Unknown Home section: " + section)
                    }
                case "close":
                    guard let decision = step["decision"] as? String,
                          ["save", "discard", "cancel"].contains(decision) else {
                        throw failure("close requires decision save, discard or cancel")
                    }
                case "workspace":
                    guard let route = step["route"] as? String, workspaceRoutes.contains(route) else {
                        throw failure("Unsupported nonmodal workspace route")
                    }
                case "live":
                    guard let args = step["args"] as? [String], !args.isEmpty, args.count <= 64,
                          !args[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw failure("live requires 1...64 strings with a nonempty command")
                    }
                case "responder":
                    let hasText = step["text"] != nil
                    let hasKey = step["key"] != nil
                    guard hasText != hasKey else {
                        throw failure("responder requires exactly one of text or key")
                    }
                    if hasText {
                        guard step["text"] is String else {
                            throw failure("responder text must be a string")
                        }
                    } else if step["key"] as? String != "return" {
                        throw failure("responder supports only key return; use shortcut for Escape")
                    }
                case "shortcut":
                    guard let key = step["key"] as? String, ["escape", "w"].contains(key) else {
                        throw failure("shortcut supports only Escape and Command-W")
                    }
                    if let raw = step["modifiers"] {
                        let allowed: Set<String> = ["command", "shift", "option", "control"]
                        guard let names = raw as? [String],
                              Set(names).isSubset(of: allowed), Set(names).count == names.count else {
                            throw failure("shortcut modifiers require unique command/shift/option/control strings")
                        }
                    }
                    if let value = step["responderFallback"], !isBoolean(value) {
                        throw failure("responderFallback requires a Boolean")
                    }
                    if let value = step["repeat"], !isBoolean(value) {
                        throw failure("repeat requires a Boolean")
                    }
                    if key == "w" {
                        guard step["modifiers"] as? [String] == ["command"],
                              step["responderFallback"] as? Bool != true else {
                            throw failure("Command-W requires modifiers [command] and no responder fallback")
                        }
                    }
                case "window-close":
                    guard let method = step["method"] as? String,
                          ["performClose", "delegate-decision"].contains(method) else {
                        throw failure("window-close requires method performClose or delegate-decision")
                    }
                case "native":
                    guard let native = step["steps"] as? [[String: Any]],
                          !native.isEmpty, native.count <= 1_000,
                          native.allSatisfy({ ($0["action"] as? String)?.isEmpty == false }) else {
                        throw failure("native requires 1...1000 native action objects")
                    }
                    // UISnapshotActions owns and validates the existing native
                    // grammar as it processes each step; do not duplicate it here.
                default:
                    break
                }
            } catch {
                throw failure("Step \(index + 1): " + error.localizedDescription)
            }
        }
    }

    static func run(path: String, host: NSView, documents: WorkspaceDocuments,
                    recorder: SnapshotGeometryRecorder) throws -> [String: Any] {
        let window = try hiddenWindow(host: host, phase: "document replay entry")
        guard window.styleMask.contains(WorkspaceWindowConfiguration.styleMask),
              window.contentView?.superview != nil,
              WorkspaceWindowConfiguration.nativeTitlebarFrame(in: window) != nil else {
            throw failure("Document replay requires the shared real titled window and native titlebar; borderless replay is unsupported")
        }
        let sourceURL = URL(fileURLWithPath: path).standardizedFileURL
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: sourceURL))
        let steps: [[String: Any]]
        if let array = object as? [[String: Any]] {
            steps = array
        } else if let document = object as? [String: Any],
                  let array = document["steps"] as? [[String: Any]] {
            guard Set(document.keys).isSubset(of: ["version", "steps"]) else {
                throw failure("Unknown document replay field")
            }
            if let version = document["version"] {
                guard isInteger(version), (version as? NSNumber)?.intValue == 1 else {
                    throw failure("Unsupported document replay version")
                }
            }
            steps = array
        } else {
            throw failure("Expected an action array or {version:1,steps:[...]}")
        }
        try validate(steps)
        let liveSession = WorkspaceDocumentLiveSession(documents: documents)

        let capturedErrors = ErrorCapture()
        capturedErrors.storeIDs = Set(documents.documents.map { ObjectIdentifier($0.store) })
        let observer = NotificationCenter.default.addObserver(
            forName: .xmindWorkspaceError, object: nil, queue: nil
        ) { notification in
            guard let source = notification.object as? MindStore else { return }
            let rawMessage = notification.userInfo?["message"] as? String ?? ""
            let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Workspace reported an error without its required message" : rawMessage
            MainActor.assumeIsolated {
                let identity = ObjectIdentifier(source)
                guard capturedErrors.storeIDs.contains(identity) ||
                        documents.documents.contains(where: { $0.store === source }) else { return }
                capturedErrors.storeIDs.insert(identity)
                capturedErrors.messages.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let windowEvents = WindowEvents()
        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: nil
        ) { _ in
            MainActor.assumeIsolated { windowEvents.willCloseCount += 1 }
        }
        defer { NotificationCenter.default.removeObserver(closeObserver) }

        var aliases: [String: UUID] = [:]
        var checkpoints: [String: Checkpoint] = [:]
        var reports: [[String: Any]] = []
        var assertionCount = 0
        var consumedErrors = 0
        var documentMotionSampling = false
        defer {
            if documentMotionSampling {
                DocumentNavigationMotion.setSnapshotMotionSampling(false, in: host)
            }
        }

        func check(_ condition: Bool, _ message: String) throws {
            assertionCount += 1
            guard condition else { throw failure("Assertion failed: " + message) }
        }
        func pendingErrors(_ phase: String) throws {
            guard capturedErrors.messages.count == consumedErrors else {
                throw failure("Workspace error [phase=\(phase)]: " +
                    capturedErrors.messages.dropFirst(consumedErrors).joined(separator: " | "))
            }
            if let message = documents.errorDescription {
                throw failure("Document controller error [phase=\(phase)]: " + message)
            }
        }
        func settle(_ phase: String) throws {
            try hiddenWindow(host: host, phase: "before " + phase)
            if let store = documents.activeStore {
                attachedCanvas(in: host, store: store, window: window)?.refresh()
            }
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
                try hiddenWindow(host: host, phase: phase)
            }
            host.layoutSubtreeIfNeeded()
            try hiddenWindow(host: host, phase: phase)
            capturedErrors.storeIDs.formUnion(documents.documents.map { ObjectIdentifier($0.store) })
        }
        func currentDocument() throws -> WorkspaceDocument {
            guard !documents.isHome, let document = documents.activeDocument else {
                throw failure("This action or assertion requires an active document")
            }
            return document
        }
        func resolve(_ reference: String) throws -> UUID {
            if reference == "active" {
                guard let id = documents.activeID else { throw failure("No active document") }
                return id
            }
            if let id = aliases[reference] { return id }
            if let id = UUID(uuidString: reference) { return id }
            throw failure("Unknown document alias or UUID: " + reference)
        }
        func fileURL(_ path: String) -> URL {
            let expanded = (path as NSString).expandingTildeInPath
            if (expanded as NSString).isAbsolutePath {
                return URL(fileURLWithPath: expanded).standardizedFileURL
            }
            return sourceURL.deletingLastPathComponent()
                .appendingPathComponent(expanded).standardizedFileURL
        }
        func preserve(_ name: String) throws {
            guard let saved = checkpoints[name] else { throw failure("Unknown checkpoint: " + name) }
            guard let document = documents.documents.first(where: { $0.id == saved.documentID }) else {
                throw failure("Checkpoint document is no longer open: " + name)
            }
            let store = document.store
            try check(saved.store === store, name + " changed MindStore identity")
            try check(store.workbook == saved.workbook, name + " changed workbook")
            try check(store.fileURL == saved.fileURL, name + " changed file URL")
            try check(store.isDirty == saved.dirty && store.savedRevision == saved.savedRevision,
                      name + " changed saved state")
            try check(store.revision == saved.revision, name + " changed revision")
            try check(store.canUndo == saved.canUndo && store.canRedo == saved.canRedo,
                      name + " changed undo/redo availability")
            try check(store.selection == saved.selection, name + " changed selection")
            try check(store.sheetIndex == saved.sheetIndex, name + " changed active sheet")
            try check(store.zoom == saved.zoom, name + " changed zoom")
            try check(store.query == saved.query, name + " changed search query")
            try check(store.focusID == saved.focusID, name + " changed branch focus")
            try check(store.fitRequest == saved.fitRequest, name + " changed fit request")
            try check(store.workspaceMode == saved.mode, name + " changed workspace mode")
            try check(store.editingID == saved.editingID, name + " changed editing request")
            try check(store.showMinimap == saved.minimap, name + " changed minimap state")
        }
        func compareCanvas(_ name: String) throws {
            guard let saved = checkpoints[name] else { throw failure("Unknown checkpoint: " + name) }
            let document = try currentDocument()
            try check(document.id == saved.documentID, name + " is not the active document")
            guard let original = saved.canvas,
                  let canvas = attachedCanvas(in: host, store: document.store, window: window) else {
                throw failure("sameCanvas requires the original and current active native canvases: " + name)
            }
            try check(canvas === original, name + " replaced the native canvas")
            let motion = canvas.snapshotMotionState()
            for key in ["presentationScale", "cameraTranslationX", "cameraTranslationY"] {
                guard let expected = saved.canvasMotion[key], let actual = motion[key],
                      expected.isFinite, actual.isFinite else {
                    throw failure("Missing finite camera diagnostic: " + key)
                }
                try check(actual == expected, name + " changed " + key)
            }
        }
        func expectations(_ expected: [String: Any], result: Bool?, routerHandled: Bool?,
                          windowShouldClose: Bool?, liveResponse: LiveResponse?,
                          didFail: Bool, after: [String: Any]) throws {
            if let value = expected["failure"] as? Bool {
                try check(didFail == value, "failure expected \(value), got \(didFail)")
            }
            if let value = expected["result"] as? Bool {
                try check(result.map { $0 == value } ?? false, "save/close result expected \(value)")
            }
            if let value = expected["routerHandled"] as? Bool {
                try check(routerHandled.map { $0 == value } ?? false,
                          "production keyboard router result expected \(value)")
            }
            if let value = expected["windowShouldClose"] as? Bool {
                try check(windowShouldClose.map { $0 == value } ?? false,
                          "native window delegate decision expected \(value)")
            }
            if let value = expected["liveOK"] as? Bool {
                try check(liveResponse.map { $0.ok == value } ?? false, "live response ok expected \(value)")
            }
            if let value = expected["liveMessage"] as? String {
                try check(liveResponse?.message == value, "live response message expected " + value)
            }
            if let value = expected["liveMode"] as? String {
                try check(liveResponse?.mode == value, "live response mode expected " + value)
            }
            if let value = expected["documentCount"] as? Int {
                try check(documents.documents.count == value, "document count expected \(value)")
            }
            if let value = expected["home"] as? Bool {
                try check(documents.isHome == value, "Home expected \(value)")
            }
            for key in ["nativeChrome", "homeVisible", "homeHittable", "windowAlive"] {
                if let value = expected[key] as? Bool {
                    guard let measured = after[key] as? Bool else {
                        throw failure("Missing measured native assertion: " + key)
                    }
                    try check(measured == value, key + " expected \(value), got \(measured)")
                }
            }
            if let reference = expected["active"] as? String {
                if reference == "none" {
                    try check(documents.activeID == nil, "expected no active document")
                } else {
                    let id = try resolve(reference)
                    try check(documents.activeID == id, "active document did not match " + reference)
                }
            }
            let storeKeys: Set<String> = [
                "dirty", "canUndo", "canRedo", "editing", "minimap", "focused",
                "mode", "selectedTitle", "filePath", "sheetIndex", "topicCount", "zoom", "query"
            ]
            if !Set(expected.keys).intersection(storeKeys).isEmpty {
                let store = try currentDocument().store
                let flags: [String: Bool] = [
                    "dirty": store.isDirty, "canUndo": store.canUndo, "canRedo": store.canRedo,
                    "editing": store.editingID != nil, "minimap": store.showMinimap,
                    "focused": store.focusID != nil
                ]
                for (key, actual) in flags {
                    if let value = expected[key] as? Bool {
                        try check(actual == value, key + " expected \(value)")
                    }
                }
                if let value = expected["mode"] as? String {
                    try check(store.workspaceMode == value, "mode expected " + value)
                }
                if let value = expected["selectedTitle"] as? String {
                    try check(store.selectedTopic?.title == value, "selected title expected " + value)
                }
                if let value = expected["query"] as? String {
                    try check(store.query == value, "query expected " + value)
                }
                if let value = expected["filePath"] as? String {
                    let expectedPath = value.isEmpty ? "" : fileURL(value).path
                    try check((store.fileURL?.standardizedFileURL.path ?? "") == expectedPath,
                              "file path expected " + expectedPath)
                }
                if let value = expected["sheetIndex"] as? Int {
                    try check(store.sheetIndex == value, "sheet index expected \(value)")
                }
                if let value = expected["topicCount"] as? Int {
                    try check(store.sheet.allTopics.count == value, "topic count expected \(value)")
                }
                if let value = (expected["zoom"] as? NSNumber)?.doubleValue {
                    try check(abs(store.zoom - value) <= 0.0001, "zoom expected \(value)")
                }
            }
            guard let named = after["namedElements"] as? [String: [String: Double]] else {
                throw failure("Document state did not report named geometry")
            }
            if let names = expected["visible"] as? [String] {
                for name in names { try check(named[name] != nil, "missing host-intersecting geometry: " + name) }
            }
            if let names = expected["absent"] as? [String] {
                for name in names { try check(named[name] == nil, "unexpected host-intersecting geometry: " + name) }
            }
            if let names = expected["missing"] as? [String] {
                for name in names {
                    guard let id = aliases[name] else { throw failure("Unknown closed-document alias: " + name) }
                    try check(!documents.documents.contains(where: { $0.id == id }),
                              "document remains open: " + name)
                }
            }
            if let names = expected["preserved"] as? [String] {
                for name in names { try preserve(name) }
            }
            if let name = expected["sameCanvas"] as? String { try compareCanvas(name) }
        }

        try pendingErrors("document replay entry")
        try settle("initial document settle")
        try pendingErrors("initial document settle")
        let initial = try state(documents: documents, host: host, recorder: recorder)
        for (index, step) in steps.enumerated() {
            let action = step["action"] as! String
            let expected = step["expect"] as? [String: Any] ?? [:]
            let countBefore = assertionCount
            var clickFailureEvidence: [String: Any]?
            do {
                try hiddenWindow(host: host, phase: "before step \(index + 1)")
                try pendingErrors("before step \(index + 1)")
                let before = try state(documents: documents, host: host, recorder: recorder)
                let errorStart = capturedErrors.messages.count
                var actionError: String?
                var result: Bool?
                var nativeActions: [String: Any]?
                var shortcutDelivery: [String: Any]?
                var nativeClose: [String: Any]?
                var lifecycleEvidence: [String: Any]?
                var motionEvidence: [String: Any]?
                var responderInput: [String: Any]?
                var uiClick: [String: Any]?
                var routerHandled: Bool?
                var windowShouldClose: Bool?
                var liveResponse: LiveResponse?
                var liveResponseJSON: [String: Any]?
                let closeCountBefore = windowEvents.willCloseCount
                var delivery = "observation only"
                do {
                    switch action {
                    case "assert":
                        break
                    case "motion-begin":
                        delivery = "Production document-content presenter with manual hidden clock"
                        guard !documentMotionSampling,
                              DocumentNavigationMotion.setSnapshotMotionSampling(true, in: host) else {
                            throw failure("Could not begin document transition sampling")
                        }
                        documentMotionSampling = true
                    case "motion-end":
                        guard documentMotionSampling else { throw failure("Document motion sampling is not active") }
                        DocumentNavigationMotion.setSnapshotMotionSampling(false, in: host)
                        documentMotionSampling = false
                    case "motion-sample":
                        guard documentMotionSampling else { throw failure("motion-sample requires motion-begin") }
                        let elapsed = (step["time"] as! NSNumber).doubleValue
                        let began = ContinuousClock.now
                        guard DocumentNavigationMotion.sampleSnapshotMotion(in: host, at: elapsed) else {
                            throw failure("Document samples require a nondecreasing hidden clock")
                        }
                        let duration = began.duration(to: .now)
                        let motion = DocumentNavigationMotion.snapshotMotionState(in: host)
                        guard motion.values.allSatisfy(\.isFinite),
                              motion["manualSampling"] == 1, motion["displayLinkRunning"] == 0 else {
                            throw failure("Document sampler lost its hidden manual-clock invariant")
                        }
                        delivery = "Production outgoing-content snapshot opacity, actual hidden host raster"
                        motionEvidence = try UISnapshotMotionFrame.capture(
                            host: host, path: fileURL(step["path"] as! String).path,
                            scale: (step["scale"] as? NSNumber)?.intValue ?? 2,
                            metadata: [
                                "kind": "production document/Home content transition, manually sampled; not physical display FPS",
                                "time": elapsed, "motion": motion,
                                "updateMilliseconds": Double(duration.components.seconds) * 1000 +
                                    Double(duration.components.attoseconds) / 1e15,
                                "documentState": try state(documents: documents, host: host, recorder: recorder)
                            ]
                        )
                    case "lifecycle-soak":
                        guard checkpoints.isEmpty, aliases.isEmpty else {
                            throw failure("Lifecycle soak requires no existing checkpoints or aliases")
                        }
                        delivery = "Production WorkspaceDocuments and actual native host lifecycle with weak release gates"
                        lifecycleEvidence = try lifecycleSoak(
                            cycles: (step["cycles"] as! NSNumber).intValue,
                            warmup: (step["warmup"] as? NSNumber)?.intValue ?? 0,
                            host: host, documents: documents, recorder: recorder, settle: settle, check: check
                        )
                    case "ui-click":
                        let element = step["element"] as! String
                        var name = element
                        if let reference = step["document"] as? String {
                            let id = try resolve(reference)
                            guard let document = documents.documents.first(where: { $0.id == id }) else {
                                throw failure("The named tab is no longer open")
                            }
                            // Dirty-close decisions are covered by the existing
                            // explicit close/save actions without opening dialogs.
                            if element == "documents.close", document.store.isDirty {
                                throw failure("Save the fixture before clicking its close control")
                            }
                            name += "." + id.uuidString
                        }
                        let method = step["method"] as? String ?? "mouse"
                        delivery = method == "mouse"
                            ? "Named geometry -> actual NSView.hitTest -> mouseDown/mouseUp in the hidden host"
                            : "Named geometry -> actual NSView.hitTest -> native accessibility button Press"
                        uiClick = try WorkspaceInputCommit.withWindowContext(
                            in: window, store: documents.commandStore
                        ) {
                            try clickControl(name, method: method, eventNumber: 30_000 + index,
                                             host: host, recorder: recorder,
                                             releaseOutside: step["releaseOutside"] as? Bool ?? false,
                                             failureEvidence: &clickFailureEvidence)
                        }
                    case "new":
                        delivery = "WorkspaceDocuments.newDocument"
                        let template = (step["template"] as? String ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if template.isEmpty {
                            _ = try documents.newDocument()
                        } else {
                            guard let descriptor = TemplateLibrary.lookup(template) else {
                                throw failure("Unknown template: " + template)
                            }
                            _ = try documents.newDocument(descriptor.makeWorkbook())
                        }
                    case "open":
                        delivery = "WorkspaceDocuments.open"
                        _ = try documents.open(fileURL(step["path"] as! String))
                    case "activate":
                        delivery = "WorkspaceDocuments.activate"
                        try documents.activate(resolve(step["document"] as! String))
                    case "home":
                        delivery = "WorkspaceDocuments.showHome"
                        try documents.showHome(section: step["section"] as? String ?? "recent")
                    case "resume":
                        delivery = "WorkspaceDocuments.resumeDocument"
                        try documents.resumeDocument()
                    case "close":
                        delivery = "WorkspaceDocuments.close / closeActive with explicit decision"
                        let decision: WorkspaceCloseDecision
                        switch step["decision"] as! String {
                        case "save": decision = .save
                        case "discard": decision = .discard
                        default: decision = .cancel
                        }
                        let destination = (step["path"] as? String).map(fileURL)
                        if let reference = step["document"] as? String {
                            result = try documents.close(resolve(reference), decision: decision, saveURL: destination)
                        } else {
                            result = try documents.closeActive(decision: decision, saveURL: destination)
                        }
                    case "save", "save-as":
                        let id = try resolve(step["document"] as? String ?? "active")
                        let destination = fileURL(step["path"] as! String)
                        if action == "save-as" {
                            delivery = "WorkspaceDocuments.saveAs with explicit destination"
                            result = try documents.saveAs(id, to: destination)
                        } else {
                            delivery = "WorkspaceDocuments.save"
                            result = try documents.save(id, to: destination)
                        }
                    case "workspace":
                        delivery = "Workspace route preflight; no parked document receives input"
                        let requested = step["route"] as! String
                        let route = requested == "map" ? "show-map" : requested
                        if documents.isHome {
                            guard route == "home" || route == "show-home" else {
                                throw failure("Workspace input is unavailable on Home")
                            }
                            delivery = "WorkspaceDocuments.showHome; Home has no attached editor"
                            try documents.showHome()
                        } else {
                            delivery = "WorkspaceView .mindMapAction notification scoped to the active host/store"
                            let store = try currentDocument().store
                            WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                                NotificationCenter.default.post(name: .mindMapAction, object: route)
                            }
                        }
                    case "live":
                        delivery = "WorkspaceDocumentLiveSession.handle(LiveRequest); in-process production adapter without socket IPC or gesture/capture callbacks"
                        let response = liveSession.handle(LiveRequest(step["args"] as! [String]))
                        liveResponse = response
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                        guard let encoded = try JSONSerialization.jsonObject(
                            with: encoder.encode(response)
                        ) as? [String: Any] else {
                            throw failure("The production live response was not a JSON object")
                        }
                        liveResponseJSON = encoded
                    case "shortcut":
                        let key = step["key"] as! String
                        let routerName = key == "w"
                            ? "WorkspaceDocumentKeyboardRouting" : "WorkspaceKeyboardRouting"
                        delivery = "Explicit NSEvent through production " + routerName + ".performShortcut"
                        let store: MindStore
                        if key == "w" {
                            // A held close shortcut must still reach the real
                            // document dispatcher after the final tab reaches Home.
                            store = documents.commandStore
                        } else {
                            store = try currentDocument().store
                        }
                        if key == "w", !window.styleMask.contains(.closable) {
                            throw failure("Command-W replay requires the original hidden window to be closable")
                        }
                        let names = step["modifiers"] as? [String] ?? []
                        var flags: NSEvent.ModifierFlags = []
                        for name in names {
                            switch name {
                            case "command": flags.insert(.command)
                            case "shift": flags.insert(.shift)
                            case "option": flags.insert(.option)
                            case "control": flags.insert(.control)
                            default: throw failure("Unsupported shortcut modifier")
                            }
                        }
                        let characters = key == "w" ? "w" : "\u{1b}"
                        let keyCode: UInt16 = key == "w" ? 13 : 53
                        guard let event = NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: flags,
                            timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil,
                            characters: characters, charactersIgnoringModifiers: characters,
                            isARepeat: step["repeat"] as? Bool ?? false, keyCode: keyCode
                        ) else { throw failure("Could not create the native shortcut event") }
                        let handled = WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                            if key == "w" {
                                return WorkspaceDocumentKeyboardRouting.performShortcut(
                                    event, in: window, documents: documents
                                )
                            }
                            return WorkspaceKeyboardRouting.performShortcut(event, in: window, store: store)
                        }
                        routerHandled = handled
                        let fallback = step["responderFallback"] as? Bool ?? false
                        let responder = window.firstResponder
                        var evidence: [String: Any] = [
                            "key": key, "modifiers": names, "routerName": routerName, "routerHandled": handled,
                            "responderFallback": fallback, "responderDelivered": false,
                            "eventType": "keyDown", "keyCode": Int(keyCode), "physicalKeyEvent": false,
                            "repeat": event.isARepeat, "isARepeat": event.isARepeat,
                            "firstResponderIdentity": NSNull(), "firstResponderClass": NSNull()
                        ]
                        if let responder {
                            evidence["firstResponderIdentity"] = String(describing: ObjectIdentifier(responder))
                            evidence["firstResponderClass"] = String(reflecting: type(of: responder))
                        }
                        shortcutDelivery = evidence
                        if !handled, fallback {
                            guard let responder else {
                                throw failure("Escape responder fallback requires an actual first responder")
                            }
                            delivery += "; explicit opt-in to the existing first responder keyDown"
                            WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                                responder.keyDown(with: event)
                            }
                            // keyDown returns Void. Delivery is evidence, not a
                            // fabricated handled result for the responder chain.
                            evidence["responderDelivered"] = true
                            shortcutDelivery = evidence
                        }
                    case "window-close":
                        let method = step["method"] as! String
                        guard window.styleMask.contains(.closable) else {
                            throw failure("Native close replay requires the original hidden window to be closable")
                        }
                        guard let delegate = window.delegate,
                              delegate.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))) else {
                            throw failure("The hidden window has no native windowShouldClose delegate")
                        }
                        let delegateClass = String(reflecting: type(of: delegate))
                        guard delegateClass.contains("DocumentWindowLifecycle"),
                              delegateClass.hasSuffix(".DelegateProxy") else {
                            throw failure("Native close replay requires the production document window delegate")
                        }
                        nativeClose = [
                            "method": method, "delegateClass": delegateClass,
                            "delegateIdentity": String(describing: ObjectIdentifier(delegate)),
                            "closable": true, "windowWillCloseCount": 0,
                            "physicalKeyEvent": false
                        ]
                        if method == "performClose" {
                            let store = try currentDocument().store
                            delivery = "Original hidden NSWindow.performClose through its production delegate; no physical Cmd-W"
                            WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                                window.performClose(nil)
                            }
                        } else {
                            guard documents.isHome else {
                                throw failure("delegate-decision is restricted to Home; use performClose for an active document")
                            }
                            delivery = "Existing production NSWindowDelegate.windowShouldClose decision only; host close is not performed"
                            guard let decision = delegate.windowShouldClose?(window) else {
                                throw failure("The production close delegate did not return a decision")
                            }
                            windowShouldClose = decision
                            nativeClose?["windowShouldClose"] = decision
                        }
                    case "responder":
                        let store = try currentDocument().store
                        try hiddenWindow(host: host, phase: "current responder input")
                        responderInput = try WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                            guard let firstResponder = window.firstResponder,
                                  let editor = WorkspaceInputCommit.activeTextEditor(in: window, store: store),
                                  editor.isEditable, editor.window === window,
                                  !editor.isHiddenOrHasHiddenAncestor else {
                                throw failure("Responder input requires the actual current editable NSTextView in the hidden host")
                            }
                            guard window.firstResponder === firstResponder else {
                                throw failure("The first responder changed before input delivery")
                            }
                            var detail: [String: Any] = [
                                "editorIdentity": String(describing: ObjectIdentifier(editor)),
                                "editorClass": String(reflecting: type(of: editor)),
                                "firstResponderIdentity": String(describing: ObjectIdentifier(firstResponder)),
                                "resolvedFrom": firstResponder === editor
                                    ? "firstResponder" : "firstResponder NSControl.currentEditor",
                                "physicalKeyEvent": false, "forcedFocus": false
                            ]
                            if let text = step["text"] as? String {
                                delivery = "Current native NSTextView responder insertText(replacementRange:)"
                                detail["method"] = "insertText"
                                detail["text"] = text
                                let replacement = NSRange(location: 0, length: (editor.string as NSString).length)
                                editor.insertText(text, replacementRange: replacement)
                            } else {
                                delivery = "Current native NSTextView responder keyDown(Return)"
                                guard let event = NSEvent.keyEvent(
                                    with: .keyDown, location: .zero, modifierFlags: [],
                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: window.windowNumber, context: nil,
                                    characters: "\r", charactersIgnoringModifiers: "\r",
                                    isARepeat: false, keyCode: 36
                                ) else { throw failure("Could not create the native Return event") }
                                detail["method"] = "keyDown"
                                detail["keyCode"] = 36
                                editor.keyDown(with: event)
                            }
                            detail["hostWindowUnchanged"] = host.window === window
                            return detail
                        }
                    case "native":
                        delivery = "Native route preflight for the current attached document"
                        let store = try currentDocument().store
                        guard let canvas = attachedCanvas(in: host, store: store, window: window) else {
                            throw failure("Native replay requires the active document's attached canvas")
                        }
                        delivery = "UISnapshotActions on the current attached native canvas and store"
                        nativeActions = try WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                            try UISnapshotActions.run(steps: step["steps"] as! [[String: Any]],
                                                      host: canvas, store: store)
                        }
                        if let count = nativeActions?["assertionCount"] as? Int { assertionCount += count }
                    default:
                        throw failure("Unsupported document action")
                    }
                } catch {
                    let message = error.localizedDescription
                    actionError = message.isEmpty ? String(describing: error) : message
                }
                // Hidden-host violations never become an expected action failure.
                try hiddenWindow(host: host, phase: "after step \(index + 1)")
                try settle("step \(index + 1) settle")
                let workspaceMessages = Array(capturedErrors.messages.dropFirst(errorStart))
                if let element = uiClick?["element"] as? String,
                   element.hasPrefix("gallery.card."), before["home"] as? Bool == true {
                    let priorIDs = Set((before["documents"] as? [[String: Any]] ?? [])
                        .compactMap { $0["id"] as? String })
                    let created = !documents.isHome &&
                        documents.documents.count == priorIDs.count + 1 &&
                        documents.activeID.map { !priorIDs.contains($0.uuidString) } == true
                    uiClick?["documentCreationObserved"] = created
                    clickFailureEvidence = uiClick
                    if !created, step["releaseOutside"] as? Bool != true, actionError == nil {
                        actionError = "The actual native template button did not open a new document; event delivery alone is not activation"
                    }
                }
                if let element = uiClick?["element"] as? String,
                   step["releaseOutside"] as? Bool == true,
                   element.hasPrefix("documents.") || element.hasPrefix("gallery.card.") {
                    let priorIDs = (before["documents"] as? [[String: Any]] ?? [])
                        .compactMap { $0["id"] as? String }
                    let cancelled = (before["home"] as? Bool) == documents.isHome &&
                        (before["activeID"] as? String) == documents.activeID?.uuidString &&
                        priorIDs == documents.documents.map { $0.id.uuidString }
                    uiClick?["cancellationObserved"] = cancelled
                    uiClick?["cancellationScope"] = "document-navigation"
                    clickFailureEvidence = uiClick
                    if !cancelled, actionError == nil {
                        actionError = "Releasing outside the native button unexpectedly changed document navigation"
                    }
                }
                var errors = actionError.map { [$0] } ?? []
                errors.append(contentsOf: workspaceMessages)
                let controllerError = documents.errorDescription
                if let message = controllerError {
                    errors.append("Document controller: " + message)
                }
                let didFail = !errors.isEmpty
                if didFail, expected["failure"] as? Bool != true {
                    throw failure(errors.joined(separator: " | "))
                }
                try check(host.window === window, "document action changed the hidden host window")
                try check(windowEvents.willCloseCount == 0,
                          "document action closed the original native host before capture")
                if nativeClose != nil {
                    nativeClose?["windowWillCloseCount"] = windowEvents.willCloseCount - closeCountBefore
                    nativeClose?["hostWindowUnchanged"] = host.window === window
                }
                if shortcutDelivery != nil {
                    shortcutDelivery?["windowWillCloseCount"] = windowEvents.willCloseCount - closeCountBefore
                    shortcutDelivery?["hostWindowUnchanged"] = host.window === window
                }
                if uiClick != nil {
                    uiClick?["windowWillCloseCount"] = windowEvents.willCloseCount - closeCountBefore
                    uiClick?["hostWindowUnchanged"] = host.window === window
                    if uiClick?["element"] as? String == "documents.home", !didFail,
                       step["releaseOutside"] as? Bool != true {
                        let beforeIDs = (before["documents"] as? [[String: Any]] ?? [])
                            .compactMap { $0["id"] as? String }
                        let retained = beforeIDs == documents.documents.map { $0.id.uuidString }
                        uiClick?["homeNavigationObserved"] = documents.isHome
                        uiClick?["homeTransitionObserved"] = before["home"] as? Bool == false && documents.isHome
                        uiClick?["documentsRetained"] = retained
                        clickFailureEvidence = uiClick
                        try check(documents.isHome, "The actual Home button did not navigate to Home")
                        try check(retained, "The actual Home button did not retain every open document")
                    }
                    clickFailureEvidence = uiClick
                }
                try check(NSApplication.shared.activationPolicy() == .prohibited &&
                          !NSApplication.shared.windows.contains(where: { $0.isVisible }),
                          "document action changed the hidden window invariant")
                if let alias = step["remember"] as? String {
                    let document = try currentDocument()
                    guard aliases[alias] == nil else { throw failure("Document alias was reused: " + alias) }
                    aliases[alias] = document.id
                }
                let after = try state(documents: documents, host: host, recorder: recorder)
                try expectations(expected, result: result, routerHandled: routerHandled,
                                 windowShouldClose: windowShouldClose, liveResponse: liveResponse,
                                 didFail: didFail, after: after)
                if let name = step["checkpoint"] as? String {
                    let document = try currentDocument()
                    checkpoints[name] = Checkpoint(
                        document: document,
                        canvas: attachedCanvas(in: host, store: document.store, window: window)
                    )
                }
                consumedErrors = capturedErrors.messages.count
                var report: [String: Any] = [
                    "step": index + 1, "action": action,
                    "label": step["label"] as? String ?? action, "delivery": delivery,
                    "before": before, "after": after, "passed": true, "failure": didFail,
                    "assertionCount": assertionCount - countBefore
                ]
                if let result { report["result"] = result }
                else if action == "save" || action == "close" { report["result"] = NSNull() }
                if didFail { report["error"] = errors.joined(separator: " | ") }
                if let nativeActions { report["nativeActions"] = nativeActions }
                if let shortcutDelivery { report["shortcutDelivery"] = shortcutDelivery }
                if let nativeClose { report["nativeClose"] = nativeClose }
                if let lifecycleEvidence { report["lifecycleSoak"] = lifecycleEvidence }
                if let motionEvidence { report["motionFrame"] = motionEvidence }
                if let responderInput { report["responderInput"] = responderInput }
                if let uiClick { report["uiClick"] = uiClick }
                if let liveResponseJSON {
                    report["liveResponse"] = liveResponseJSON
                    report["liveArgs"] = step["args"]
                }
                if let alias = step["remember"] as? String { report["remember"] = alias }
                if let name = step["checkpoint"] as? String { report["checkpoint"] = name }
                if let route = step["route"] as? String { report["route"] = route }
                if didFail, expected["failure"] as? Bool == true, let controllerError {
                    // The after-state and error above retain the evidence. Only
                    // an explicitly expected, successfully asserted error is
                    // acknowledged, so a later step does not inherit this alert.
                    guard documents.errorDescription == controllerError else {
                        throw failure("Document controller error changed before acknowledgement")
                    }
                    documents.errorDescription = nil
                    report["errorAcknowledged"] = true
                    try hiddenWindow(host: host, phase: "expected error acknowledgement")
                }
                reports.append(report)
            } catch {
                let diagnostic = clickFailureEvidence.map {
                    nativeClickFailureContext($0, home: documents.isHome,
                                              documentCount: documents.documents.count)
                } ?? ""
                throw failure("Step \(index + 1) (\(action)): " + error.localizedDescription + diagnostic)
            }
        }
        try hiddenWindow(host: host, phase: "document replay completion")
        try pendingErrors("document replay completion")
        return [
            "kind": "Production document routes, scoped native responders and explicitly identified in-process UI control actions; no physical or OS input",
            "passed": true, "stepCount": steps.count,
            "actionCount": steps.filter { ($0["action"] as? String) != "assert" }.count,
            "assertionCount": assertionCount, "steps": reports,
            "initial": initial, "final": try state(documents: documents, host: host, recorder: recorder),
            "aliases": aliases.mapValues { $0.uuidString },
            "coordinateSpace": "Named host-top-left frames plus window-base native chrome, whole ancestor bounds and native frame-root hits; no physical input",
            "windowVisible": false, "activationPolicy": "prohibited"
        ]
    }
}
