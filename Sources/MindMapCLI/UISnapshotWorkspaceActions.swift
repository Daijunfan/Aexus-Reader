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

/// Shared WorkspaceView routing evidence inside the hidden host.
/// This does not represent physical button clicks or operating-system input.
@MainActor enum UISnapshotWorkspaceActions {
    @MainActor private final class ErrorCapture {
        var messages: [String] = []
    }
    private static let allowed: Set<String> = [
        "assert", "map", "show-map", "outline", "show-outline", "code", "show-code", "pitch", "show-pitch",
        "zen", "show-zen", "tasks", "show-tasks", "close-mode", "marker", "markers",
        "inspector", "find", "insert", "details", "notes", "boundary-style", "boundary-details",
        "minimap", "zoom-in", "zoom-out", "zoom-reset", "focus", "fit",
        "child", "sibling", "undo", "redo", "escape", "outline-edit-commit", "outline-save-json"
    ]
    private static let expectationKeys: Set<String> = [
        "mode", "selection", "selectedTitle", "selectedParent", "topicCount", "revisionDelta",
        "canUndo", "canRedo", "editing", "dirty", "minimap", "focused", "focus", "zoom",
        "visible", "absent", "geometry", "unchangedDocument", "unchangedSelection", "routerHandled"
    ]
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "AexusMind.WorkspaceActions", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func validateExpectations(_ expected: [String: Any]) throws {
        guard !expected.isEmpty else { throw failure("Empty workspace assertion") }
        guard Set(expected.keys).isSubset(of: expectationKeys) else {
            throw failure("Unknown workspace expectation key")
        }
        for key in ["topicCount", "revisionDelta"] where expected[key] != nil {
            guard let value = expected[key] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue.isFinite, Int(exactly: value.doubleValue) != nil else {
                throw failure("Expected integer assertion: " + key)
            }
        }
        for key in ["canUndo", "canRedo", "editing", "dirty", "minimap", "focused",
                    "unchangedDocument", "unchangedSelection", "routerHandled"] where expected[key] != nil {
            guard let value = expected[key] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else {
                throw failure("Expected Boolean assertion: " + key)
            }
        }
        for key in ["mode", "selectedTitle", "selectedParent", "focus"] where expected[key] != nil {
            guard expected[key] is String else {
                throw failure("Expected string assertion: " + key)
            }
        }
        for key in ["selection", "visible", "absent"] where expected[key] != nil {
            guard let values = expected[key] as? [String] else {
                throw failure("Expected string array assertion: " + key)
            }
            if key != "selection", values.isEmpty {
                throw failure("Expected nonempty geometry assertion array: " + key)
            }
        }
        if let raw = expected["zoom"] {
            guard let value = raw as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else {
                throw failure("Expected finite numeric assertion: zoom")
            }
        }
        if let raw = expected["geometry"] {
            guard let geometries = raw as? [String: Any], !geometries.isEmpty else {
                throw failure("Expected nonempty geometry assertions")
            }
            let geometryKeys: Set<String> = ["x", "y", "width", "height"]
            for (name, rawDimensions) in geometries {
                guard let dimensions = rawDimensions as? [String: Any], !dimensions.isEmpty,
                      Set(dimensions.keys).isSubset(of: geometryKeys) else {
                    throw failure("Expected nonempty x/y/width/height assertions for geometry: " + name)
                }
                for (key, rawValue) in dimensions {
                    guard let value = rawValue as? NSNumber,
                          CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else {
                        throw failure("Expected finite numeric geometry assertion: " + name + "." + key)
                    }
                }
            }
        }
    }
    private static func findCanvas(_ view: NSView, store: MindStore) -> MapCanvas? {
        if let canvas = view as? MapCanvas, canvas.store === store, canvas.window != nil,
           !canvas.isHiddenOrHasHiddenAncestor,
           (canvas.workspaceRole.rawValue == store.workspaceMode
            || (store.workspaceMode == "code" && canvas.workspaceRole == .map)) {
            return canvas
        }
        for child in view.subviews {
            if let canvas = findCanvas(child, store: store) { return canvas }
        }
        return nil
    }
    private static func rect(_ value: CGRect) -> [String: Double] {
        ["x": value.minX, "y": value.minY, "width": value.width, "height": value.height]
    }

    static func run(path: String, host: NSView, store: MindStore,
                    recorder: SnapshotGeometryRecorder) throws -> [String: Any] {
        let app = NSApplication.shared
        guard let window = host.window else { throw failure("Workspace replay needs a snapshot host window") }
        let workspaceErrors = ErrorCapture()
        // WorkspaceView reports errors synchronously on the main actor under
        // prohibited activation; never turn a real error into a successful replay.
        let errorObserver = NotificationCenter.default.addObserver(
            forName: .xmindWorkspaceError, object: nil, queue: nil
        ) { notification in
            guard let source = notification.object as? MindStore, source === store else { return }
            let message = notification.userInfo?["message"] as? String ??
                "Workspace reported an error without its required message"
            MainActor.assumeIsolated { workspaceErrors.messages.append(message) }
        }
        defer { NotificationCenter.default.removeObserver(errorObserver) }
        func offscreen(_ phase: String = "workspace replay") throws {
            let policy = app.activationPolicy()
            let visibleWindows = app.windows.filter(\.isVisible)
            let messages = workspaceErrors.messages.joined(separator: " | ")
            guard policy == .prohibited, !window.isVisible,
                  visibleWindows.isEmpty,
                  window.attachedSheet == nil, app.modalWindow == nil else {
                let classes = visibleWindows.map { String(describing: type(of: $0)) }.joined(separator: ",")
                let attached = window.attachedSheet.map { String(describing: type(of: $0)) } ?? "nil"
                let modal = app.modalWindow.map { String(describing: type(of: $0)) } ?? "nil"
                throw failure("Workspace replay requires prohibited activation and no visible windows or dialogs" +
                    " [phase=\(phase), activationPolicy=\(policy.rawValue), hostVisible=\(window.isVisible)," +
                    " visibleWindowCount=\(visibleWindows.count), visibleWindowClasses=[\(classes)]," +
                    " attachedSheet=\(attached), modalWindow=\(modal)]" +
                    (messages.isEmpty ? "" : " Workspace errors: " + messages))
            }
            if !workspaceErrors.messages.isEmpty {
                throw failure("Workspace error [phase=\(phase)]: " + messages)
            }
        }
        try offscreen()
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let object = try JSONSerialization.jsonObject(with: data)
        let steps: [[String: Any]]
        if let array = object as? [[String: Any]] { steps = array }
        else if let document = object as? [String: Any], let array = document["steps"] as? [[String: Any]] {
            guard document["version"] == nil || (document["version"] as? Int) == 1 else {
                throw failure("Unsupported workspace action document version")
            }
            steps = array
        } else { throw failure("Expected an action array or {version:1,steps:[...]}") }
        guard !steps.isEmpty, steps.count <= 200 else { throw failure("Workspace replay requires 1...200 steps") }
        // Inspect every route before delivery. No file panel, sheet, alert, or
        // clipboard operation is reachable through this whitelist.
        for (index, step) in steps.enumerated() {
            guard let action = step["action"] as? String, allowed.contains(action) else {
                throw failure("Step \(index + 1): unsupported in-host workspace action")
            }
            var fields: Set<String> = ["action", "expect", "label"]
            if action == "escape" {
                fields.insert("responderFallback")
                if let raw = step["responderFallback"] {
                    guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                        throw failure("Step \(index + 1): responderFallback requires a Boolean")
                    }
                }
            }
            if action == "outline-edit-commit" || action == "outline-save-json" {
                fields.insert("text")
                guard let text = step["text"] as? String,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      text.utf16.count <= 4096 else {
                    throw failure("Step \(index + 1): " + action + " requires nonempty text up to 4096 UTF-16 units")
                }
            }
            guard Set(step.keys).isSubset(of: fields) else {
                throw failure("Step \(index + 1): unknown workspace action field")
            }
            if action == "assert", step["expect"] == nil {
                throw failure("Step \(index + 1): assert requires nonempty expect")
            }
            if let value = step["expect"] {
                guard let expected = value as? [String: Any] else {
                    throw failure("Step \(index + 1): malformed expectation")
                }
                do {
                    try validateExpectations(expected)
                    if expected["routerHandled"] != nil, action != "escape" {
                        throw failure("routerHandled requires an Escape action")
                    }
                } catch { throw failure("Step \(index + 1): " + error.localizedDescription) }
            }
        }
        var assertionCount = 0
        var reports: [[String: Any]] = []

        func deliver(_ action: String) {
            // Route every notification to this exact hidden host and store,
            // including when other retained workspaces share the same window.
            WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                NotificationCenter.default.post(name: .mindMapAction, object: action)
            }
        }
        func escape(responderFallback: Bool) throws -> (handled: Bool, evidence: [String: Any]) {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53
            ) else { throw failure("Could not create the native Escape event") }
            let responder = window.firstResponder
            let handled = WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                WorkspaceKeyboardRouting.performShortcut(event, in: window, store: store)
            }
            var evidence: [String: Any] = [
                "routerName": "WorkspaceKeyboardRouting", "routerHandled": handled,
                "keyCode": 53, "eventType": "keyDown", "physicalKeyEvent": false,
                "responderFallback": responderFallback, "responderDelivered": false
            ]
            if let responder {
                evidence["firstResponderClass"] = String(reflecting: type(of: responder))
            }
            if !handled, responderFallback {
                guard let responder else {
                    throw failure("Escape responder fallback requires an actual first responder")
                }
                WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                    responder.keyDown(with: event)
                }
                // Delivery to keyDown has no handled result. Keep it separate
                // from the production router's observed Boolean response.
                evidence["responderDelivered"] = true
            }
            return (handled, evidence)
        }
        func settle(_ phase: String = "workspace settle") throws {
            try offscreen("before " + phase)
            // Retained inactive canvases are not targets for the current workspace mode.
            findCanvas(host, store: store)?.refresh()
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
                try offscreen(phase)
            }
            host.layoutSubtreeIfNeeded()
            try offscreen(phase)
        }
        func visibleFrames() -> [String: CGRect] {
            recorder.frames.filter { _, frame in
                frame.minX.isFinite && frame.minY.isFinite && frame.width.isFinite && frame.height.isFinite &&
                    frame.width > 0 && frame.height > 0 && frame.intersects(host.bounds)
            }
        }
        func state() -> [String: Any] {
            var result: [String: Any] = [
                "mode": store.workspaceMode, "revision": store.revision,
                "topicCount": store.sheet.allTopics.count, "sheetIndex": store.sheetIndex,
                "selection": store.selection.map(\.uuidString).sorted(),
                "selectedTitle": store.selectedTopic?.title ?? "",
                "editing": store.editingID != nil, "canUndo": store.canUndo, "canRedo": store.canRedo,
                "dirty": store.isDirty, "minimap": store.showMinimap, "zoom": store.zoom,
                "focused": store.focusID != nil, "fitRequest": store.fitRequest,
                "namedElements": visibleFrames().mapValues(rect),
                "visibleWindowCount": app.windows.filter(\.isVisible).count,
                "activationPolicy": "prohibited", "canvasPresent": findCanvas(host, store: store) != nil
            ]
            result["selectedID"] = store.selectedID.map { $0.uuidString as Any } ?? NSNull()
            result["focusID"] = store.focusID.map { $0.uuidString as Any } ?? NSNull()
            return result
        }
        func check(_ condition: Bool, _ message: String) throws {
            assertionCount += 1
            guard condition else { throw failure("Assertion failed: " + message) }
        }
        func resolve(_ reference: String) throws -> UUID {
            if reference == "root" { return store.sheet.root.id }
            if reference == "selected", let id = store.selectedID { return id }
            if let id = UUID(uuidString: reference), store.sheet.find(id) != nil { return id }
            let matches = store.sheet.allTopics.filter { $0.title == reference }
            guard matches.count == 1 else { throw failure("Topic not found or ambiguous: " + reference) }
            return matches[0].id
        }
        func expectations(_ expected: [String: Any], before: [String: Any],
                          beforeBook: Workbook, beforeSelection: Set<UUID>, routerHandled: Bool?) throws {
            let after = state(), frames = visibleFrames()
            if let handled = expected["routerHandled"] as? Bool {
                try check(routerHandled.map { $0 == handled } ?? false, "Escape router handled result did not match")
            }
            if let mode = expected["mode"] as? String {
                try check(store.workspaceMode == mode, "mode expected \(mode), got \(store.workspaceMode)")
            }
            if let count = expected["topicCount"] as? Int {
                try check(store.sheet.allTopics.count == count, "topic count expected \(count)")
            }
            if let delta = expected["revisionDelta"] as? Int, let old = before["revision"] as? Int {
                try check(store.revision - old == delta, "revision delta expected \(delta)")
            }
            for key in ["canUndo", "canRedo", "editing", "dirty", "minimap", "focused"] {
                if let value = expected[key] as? Bool { try check((after[key] as? Bool) == value, "\(key) expected \(value)") }
            }
            if let refs = expected["selection"] as? [String] {
                let ids = Set(try refs.map(resolve))
                try check(store.selection == ids, "selection did not match")
            }
            if let title = expected["selectedTitle"] as? String {
                try check(store.selectedTopic?.title == title, "selected title expected " + title)
            }
            if let parent = expected["selectedParent"] as? String {
                guard let selected = store.selectedID else { throw failure("No selected topic for parent assertion") }
                let id = try resolve(parent)
                try check(store.sheet.parent(of: selected) == id, "selected topic parent did not match")
            }
            if let focus = expected["focus"] as? String {
                let id = try resolve(focus)
                try check(store.focusID == id, "focused topic did not match")
            }
            if let zoom = (expected["zoom"] as? NSNumber)?.doubleValue {
                guard zoom.isFinite else { throw failure("Expected zoom must be finite") }
                try check(abs(store.zoom - zoom) <= 0.0001, "zoom expected \(zoom), got \(store.zoom)")
            }
            if let unchanged = expected["unchangedDocument"] as? Bool {
                try check((store.workbook == beforeBook) == unchanged,
                          unchanged ? "route unexpectedly changed workbook" : "route did not change workbook")
            }
            if let unchanged = expected["unchangedSelection"] as? Bool {
                try check((store.selection == beforeSelection) == unchanged,
                          unchanged ? "route unexpectedly changed selection" : "route did not change selection")
            }
            if let names = expected["visible"] as? [String] {
                for name in names { try check(frames[name] != nil, "missing host-intersecting geometry: " + name) }
            }
            if let names = expected["absent"] as? [String] {
                for name in names { try check(frames[name] == nil, "unexpected host-intersecting geometry: " + name) }
            }
            if let geometries = expected["geometry"] as? [String: [String: Double]] {
                for (name, dimensions) in geometries {
                    guard let frame = frames[name] else { throw failure("Missing geometry for " + name) }
                    let actual = rect(frame)
                    for (key, value) in dimensions {
                        guard value.isFinite, let measured = actual[key] else { throw failure("Invalid geometry field: " + key) }
                        try check(abs(measured - value) <= 0.6, "\(name).\(key) expected \(value), got \(measured)")
                    }
                }
            }
        }

        func commitOutlineInput(_ text: String, saveJSON: Bool = false) throws -> [String: Any] {
            try check(store.workspaceMode == "outline" && findCanvas(host, store: store) == nil,
                      "Outline input replay requires the actual Outline view")
            try check(!store.canUndo && !store.canRedo,
                      "Outline input transaction proof requires a fresh history")
            guard let id = store.selectedID, let topic = store.sheet.find(id) else {
                throw failure("Outline input replay needs an existing selected topic")
            }
            try check(topic.title != text, "Outline replacement must change the selected title")
            let originalBook = store.workbook
            let originalSelection = store.selection
            let originalRevision = store.revision
            let originalSheet = store.sheetIndex
            var nativeJSONURL: URL?
            if saveJSON {
                // A uniquely created directory prevents touching an existing user
                // file. Seed a real uppercase .JSON before assigning fileURL, so
                // the actual Save action cannot enter its native panel branch.
                let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
                    .appendingPathComponent("outline-save-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                let url = directory.appendingPathComponent("Native.JSON")
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try encoder.encode(originalBook).write(to: url, options: .atomic)
                store.markSaved(url: url)
                nativeJSONURL = url
            }
            var saveInvocation = 0
            func commitThroughRequestedRoute() throws {
                if let url = nativeJSONURL {
                    try check(store.fileURL == url && FileManager.default.fileExists(atPath: url.path),
                              "Workspace Save must have its existing isolated JSON fileURL")
                    saveInvocation += 1
                    try offscreen("before Workspace Save \(saveInvocation)")
                    // Supply the real hidden host only while the ordinary Save
                    // handler runs. The handler still owns commit and serialization.
                    deliver("save")
                    try offscreen("after Workspace Save \(saveInvocation)")
                } else {
                    try WorkspaceInputCommit.commit(in: window, store: store)
                }
            }
            // This is the normal editing request consumed by OutlineView.
            // Text itself must travel through its real native field editor.
            store.editingID = id
            try settle()
            guard let editor = window.firstResponder as? NSTextView,
                  editor.isEditable, editor.window === window,
                  editor.isDescendant(of: host), !editor.isHiddenOrHasHiddenAncestor,
                  editor.bounds.width > 0, editor.bounds.height > 0 else {
                let actual = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
                throw failure("Hidden Outline focus unavailable: expected its actual editable NSTextView, got " + actual)
            }
            try check(store.editingID == id, "Outline did not retain the requested topic editor")
            try check(editor.string == topic.title,
                      "The actual native responder is not editing the selected Outline title")
            try check(!editor.hasMarkedText(), "Outline text replay unexpectedly began with marked composition")
            let editorClass = String(describing: type(of: editor))
            let fieldEditor = editor.isFieldEditor
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            try settle()
            try check(window.firstResponder === editor && editor.string == text,
                      "Outline replacement text did not reach the active native editor")
            try check(store.workbook == originalBook && store.revision == originalRevision,
                      "Typing should remain an uncommitted Outline draft")
            try check(store.editingID == id, "Outline draft ended before the explicit shared commit")

            try commitThroughRequestedRoute()
            // Check immediately on return: no extra settling may manufacture a
            // successful synchronous commit after the caller would have saved.
            try check(store.sheet.find(id)?.title == text && store.editingID == nil,
                      "Shared commit did not synchronously finish the Outline title")
            try check(store.revision == originalRevision + 1,
                      "Outline commit must create exactly one document revision")
            var expectedBook = originalBook
            expectedBook.sheets[originalSheet].update(id) { $0.title = text }
            try check(store.workbook == expectedBook && store.selection == originalSelection,
                      "Outline commit changed more than the intended topic title")
            try check(store.canUndo && !store.canRedo, "Outline commit did not create undoable history")
            func verifyNativeJSONSave(_ invocation: Int) throws {
                guard let url = nativeJSONURL else { return }
                let label = "Workspace Save \(invocation)"
                let savedData = try Data(contentsOf: url)
                try check(savedData.first == 0x7B, label + " wrote non-JSON bytes to .JSON")
                let savedBook = try JSONDecoder().decode(Workbook.self, from: savedData)
                var expectedSavedBook = expectedBook
                let savedSheet = expectedBook.sheets[originalSheet]
                expectedSavedBook.metadata["activeSheetId"] = .string(savedSheet.foreignID ?? savedSheet.id.uuidString)
                try check(savedBook == expectedSavedBook && savedBook.sheets[originalSheet].find(id)?.title == text,
                          label + " did not serialize the complete Unicode draft and active sheet")
                try check(!store.isDirty && store.fileURL == url,
                          label + " did not mark the correct JSON document clean")
            }
            // Prove the first Save succeeded before an idempotent retry can write
            // the draft and conceal an internally caught first-call failure.
            try verifyNativeJSONSave(1)
            let committedRevision = store.revision
            try commitThroughRequestedRoute()
            try check(store.workbook == expectedBook && store.revision == committedRevision &&
                      store.canUndo && !store.canRedo && store.editingID == nil,
                      "Repeating the shared commit must be idempotent")

            try verifyNativeJSONSave(2)
            deliver("undo")
            try settle()
            try check(store.workbook == originalBook && store.selection == originalSelection,
                      "One shared Undo did not restore the entire original document")
            try check(!store.canUndo && store.canRedo && store.editingID == nil,
                      "Outline title created more than one undo transaction")
            deliver("redo")
            try settle()
            try check(store.workbook == expectedBook && store.selection == originalSelection,
                      "One shared Redo did not restore the committed Outline title")
            try check(store.canUndo && !store.canRedo && store.editingID == nil,
                      "Outline redo/history state is inconsistent")
            try check(store.revision == originalRevision + 3,
                      "Expected exactly one commit, one Undo and one Redo")
            try offscreen()
            var result: [String: Any] = [
                "kind": saveJSON ? "Actual hidden Outline input through Workspace Save to native JSON" :
                    "Actual hidden Outline NSTextView input and synchronous shared commit",
                "editorClass": editorClass, "isFieldEditor": fieldEditor,
                "topicID": id.uuidString, "originalTitle": topic.title, "committedTitle": text,
                "commitRevisionDelta": 1, "totalRevisionDelta": 3,
                "synchronousCommit": true, "idempotentRepeat": true,
                "singleUndoRestoredOriginal": true, "singleRedoRestoredCommit": true,
                "windowVisible": false, "activationPolicy": "prohibited"
            ]
            if let url = nativeJSONURL {
                result["usedWorkspaceSave"] = true
                result["nativeJSONPath"] = url.path
                result["nativeJSONReadbackMatched"] = true
                result["firstSaveJSONReadbackMatched"] = true
                result["repeatedSaveJSONReadbackMatched"] = true
                result["inputWindowContext"] = "Explicit hidden host, scoped to the exact MindStore during each synchronous Save notification"
                result["savePanelRequired"] = false
            }
            return result
        }

        try settle()
        let initial = state()
        for (index, step) in steps.enumerated() {
            let action = step["action"] as! String // Validated before any delivery.
            let route = action == "map" ? "show-map" : action
            let before = state(), beforeBook = store.workbook, beforeSelection = store.selection
            let countBefore = assertionCount
            do {
                try offscreen()
                var outlineInput: [String: Any]?
                var shortcutDelivery: [String: Any]?
                var routerHandled: Bool?
                if route == "outline-edit-commit" || route == "outline-save-json" {
                    outlineInput = try commitOutlineInput(step["text"] as! String, saveJSON: route == "outline-save-json")
                } else if route == "escape" {
                    let result = try escape(responderFallback: step["responderFallback"] as? Bool ?? false)
                    routerHandled = result.handled
                    shortcutDelivery = result.evidence
                } else if route != "assert" {
                    deliver(route)
                }
                try settle()
                try check(app.activationPolicy() == .prohibited, "activation policy changed")
                try check(!window.isVisible && !app.windows.contains(where: { $0.isVisible }), "window became visible")
                if let expected = step["expect"] as? [String: Any] {
                    try expectations(expected, before: before, beforeBook: beforeBook,
                                     beforeSelection: beforeSelection, routerHandled: routerHandled)
                }
                var item: [String: Any] = [
                    "step": index + 1, "action": action, "route": route,
                    "label": step["label"] as? String ?? action,
                    "delivery": route == "assert" ? "observation only" :
                        route == "escape" ? "Explicit NSEvent through production WorkspaceKeyboardRouting.performShortcut" :
                        route == "outline-save-json" ? "Actual Outline NSTextView input and Workspace Save with an existing isolated .JSON fileURL" :
                        route == "outline-edit-commit" ? "Outline editing request, actual NSTextView input, shared commit and history routes" :
                        "WorkspaceView .mindMapAction notification",
                    "before": before, "after": state(), "passed": true,
                    "assertionCount": assertionCount - countBefore
                ]
                if let outlineInput { item["outlineInputCommit"] = outlineInput }
                if let shortcutDelivery { item["shortcut"] = shortcutDelivery }
                reports.append(item)
            } catch { throw failure("Step \(index + 1) (\(action)): " + error.localizedDescription) }
        }
        return [
            "kind": "Shared WorkspaceView routes, production Escape shortcuts and hidden Outline native input; not physical button clicks or OS input",
            "passed": true, "actionCount": steps.filter { ($0["action"] as? String) != "assert" }.count,
            "assertionCount": assertionCount, "steps": reports, "initial": initial, "final": state(),
            "coordinateSpace": "host-intersecting named logical frames; no occlusion inference",
            "windowVisible": false, "activationPolicy": "prohibited"
        ]
    }
}
