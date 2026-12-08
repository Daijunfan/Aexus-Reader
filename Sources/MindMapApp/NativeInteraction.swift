import AppKit
import Foundation
import MindMapCore
import MindMapCanvas
import MindMapUI

/// App-scoped native event automation. Never activates a window or posts global input.
@MainActor enum NativeInteraction {
    static func error(_ message: String) -> NSError {
        NSError(domain: "AexusMind.Gesture", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func window(forInteraction: Bool = false, preferredHost: NSWindow? = nil) throws -> NSWindow {
        guard NSApp.activationPolicy() != .prohibited, !NSApp.isHidden else {
            throw error("Native window interaction is unavailable in a hidden or offscreen application; use ui-snapshot")
        }
        func visible(_ window: NSWindow) -> Bool {
            window.isVisible && !window.isMiniaturized && window.alphaValue > 0 &&
                window.contentView != nil && NSScreen.screens.contains { $0.frame.intersects(window.frame) }
        }
        let candidate = preferredHost ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: visible)
        guard let window = candidate, visible(window) else {
            throw error("No visible Aexus workspace")
        }
        if forInteraction {
            // Home has no mounted document observer; its key-window fallback
            // must still never treat a color/tool panel as the workspace.
            guard !(window is NSPanel) else {
                throw error("Close the active panel before sending workspace gestures")
            }
            guard NSApp.isActive, window.isKeyWindow else {
                throw error("Native gestures require the already-active Aexus workspace; no window was activated")
            }
            guard window.attachedSheet == nil, window.sheetParent == nil,
                  NSApp.modalWindow == nil else {
                throw error("Close the active dialog before sending workspace gestures")
            }
        }
        return window
    }

    static func canvas(_ view: NSView?, store: MindStore) -> MapCanvas? {
        guard let view, !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0 else { return nil }
        // Map and Zen can share a store while both native hosts remain attached.
        // Only the current mode's canvas owns its camera and receives gestures.
        if let canvas = view as? MapCanvas, canvas.store === store,
           canvas.workspaceRole.rawValue == store.workspaceMode,
           !canvas.visibleRect.isEmpty { return canvas }
        for child in view.subviews {
            if let canvas = canvas(child, store: store) { return canvas }
        }
        return nil
    }

    /// Hit-test the window's real content hierarchy before addressing the canvas
    /// directly. An in-host overlay or native control must retain its input.
    static func requireExposed(_ point: CGPoint, on canvas: MapCanvas, in window: NSWindow) throws {
        guard canvas.window === window, !canvas.isHiddenOrHasHiddenAncestor,
              canvas.alphaValue > 0, canvas.bounds.contains(point),
              canvas.visibleRect.contains(point), let content = window.contentView else {
            throw error("Topic is not visible in the editable canvas")
        }
        // NSView.hitTest receives a point in its superview's coordinates.
        let hitPoint = canvas.convert(point, to: content.superview)
        guard content.hitTest(hitPoint) === canvas else {
            throw error("The topic is covered by an editor, panel or workspace overlay")
        }
    }

    static func perform(_ args: [String], store: MindStore, documents: WorkspaceDocuments? = nil) throws {
        guard let command = args.first else { throw error("gesture key|type|click|drag|click-point|drag-point") }
        // Bind replay to this document's existing host. A key color panel or
        // another document window must not receive a command for this store.
        guard let host = WorkspaceInputCommit.hostWindow(store: store) else {
            throw error("The requested document has no active native workspace")
        }
        let window = try Self.window(forInteraction: true, preferredHost: host)
        // Welcome/templates retain the map under their overlay. Only Map and
        // Zen expose an editable canvas; both must still pass real hit testing.
        let canvas = ["map", "zen"].contains(store.workspaceMode)
            ? Self.canvas(window.contentView, store: store) : nil
        func arg(_ index: Int) throws -> String {
            guard args.indices.contains(index) else { throw error("Missing gesture argument") }
            return args[index]
        }
        func flags(_ value: String) throws -> NSEvent.ModifierFlags {
            var result: NSEvent.ModifierFlags = []
            for token in value.lowercased().split(separator: ",") {
                switch token.trimmingCharacters(in: .whitespaces) {
                case "cmd", "command": result.insert(.command)
                case "shift": result.insert(.shift)
                case "opt", "option", "alt": result.insert(.option)
                case "ctrl", "control": result.insert(.control)
                case "double": break // Accepted by the click command, not a modifier.
                default: throw error("Unknown modifier: " + String(token))
                }
            }
            return result
        }
        func find(_ value: String) throws -> UUID {
            if value == "root" { return store.sheet.root.id }
            if let id = UUID(uuidString: value) {
                guard store.sheet.find(id) != nil else { throw error("Topic not found: " + value) }
                return id
            }
            let matches = store.sheet.allTopics.filter { $0.title == value }
            guard matches.count == 1 else { throw error("Topic not found or ambiguous: " + value) }
            return matches[0].id
        }
        func pointer(_ type: NSEvent.EventType, _ point: CGPoint, _ canvas: MapCanvas,
                     _ modifiers: NSEvent.ModifierFlags = [], _ count: Int = 1) throws {
            guard let event = NSEvent.mouseEvent(
                with: type, location: canvas.convert(point, to: nil), modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseUp ? 0 : 1
            ) else { throw error("Could not synthesize pointer event") }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            case .leftMouseUp: canvas.mouseUp(with: event)
            default: break
            }
        }
        func windowPoint(_ index: Int, relative: Bool = false) throws -> CGPoint {
            guard let view = window.contentView,
                  let x = Double(try arg(index)), let y = Double(try arg(index + 1)),
                  x.isFinite, y.isFinite else { throw error("Expected finite window coordinates x y") }
            let bounds = view.bounds
            let limitX = relative ? 1 : bounds.width, limitY = relative ? 1 : bounds.height
            guard x >= 0, y >= 0, x <= limitX, y <= limitY else {
                throw error(relative ? "Relative coordinates must be between 0 and 1" : "Point outside window content")
            }
            let dx = relative ? bounds.width * x : x, dy = relative ? bounds.height * y : y
            return view.convert(CGPoint(x: bounds.minX + dx,
                                        y: view.isFlipped ? bounds.minY + dy : bounds.maxY - dy), to: nil)
        }
        func windowPointer(_ type: NSEvent.EventType, _ point: CGPoint, _ count: Int = 1) throws {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseUp ? 0 : 1
            ) else { throw error("Could not create window event") }
            window.sendEvent(event)
        }
        switch command {
        case "click-point", "click-relative":
            let point = try windowPoint(1, relative: command == "click-relative")
            let count = args.contains("double") ? 2 : 1
            try windowPointer(.leftMouseDown, point, count)
            try windowPointer(.leftMouseUp, point, count)
        case "drag-point":
            let start = try windowPoint(1), end = try windowPoint(3)
            try windowPointer(.leftMouseDown, start)
            for index in 1...12 {
                let fraction = CGFloat(index) / 12
                try windowPointer(.leftMouseDragged, CGPoint(
                    x: start.x + (end.x - start.x) * fraction,
                    y: start.y + (end.y - start.y) * fraction))
            }
            try windowPointer(.leftMouseUp, end)
        case "key":
            let requestedKey = try arg(1).lowercased()
            // A main-keyboard plus is Shift-Equal; keypad plus has its own code.
            let key = requestedKey == "+" ? "=" : requestedKey
            var modifiers = try flags(args.count > 2 ? args[2] : "")
            if requestedKey == "+" { modifiers.insert(.shift) }
            let keypad: [String: (UInt16, String)] = [
                "keypad-plus": (69, "+"), "keypad-minus": (78, "-"),
                "keypad-equals": (81, "="), "keypad-0": (82, "0")
            ]
            let isKeypad = keypad[key] != nil
            if isKeypad { modifiers.insert(.numericPad) }
            let special: [String: (UInt16, String)] = [
                "tab": (48, "\t"), "return": (36, "\r"), "enter": (76, "\r"),
                "space": (49, " "), "delete": (51, "\u{7F}"), "backspace": (51, "\u{7F}"),
                "forward-delete": (117, "\u{F728}"), "escape": (53, "\u{1B}"),
                "left": (123, "\u{F702}"), "right": (124, "\u{F703}"),
                "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
                "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"),
                "page-up": (116, "\u{F72C}"), "page-down": (121, "\u{F72D}"),
                "f2": (120, "\u{F705}")
            ]
            let codes: [String: UInt16] = [
                "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6,
                "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
                "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
                "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
                "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32,
                "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39,
                "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
                "m": 46, ".": 47, "`": 50
            ]
            guard let pair = keypad[key] ?? special[key] ?? codes[key].map({ ($0, key) }) else {
                throw error("Unknown key: " + key + "; use gesture type for text")
            }
            let shifted: [String: String] = [
                "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^",
                "7": "&", "8": "*", "9": "(", "0": ")", "-": "_", "=": "+",
                "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"",
                ",": "<", ".": ">", "/": "?", "`": "~"
            ]
            let characters = modifiers.contains(.shift) && !isKeypad
                ? (shifted[key] ?? pair.1.uppercased()) : pair.1
            // Respect the existing responder, including controls and overlays.
            // A synthetic key must not take canvas focus from another UI element.
            if window.firstResponder is MapCanvas, canvas == nil {
                throw error("The editable canvas is covered or unavailable in this workspace mode")
            }
            for type: NSEvent.EventType in [.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: pair.0
                ) else { throw error("Could not synthesize key event") }
                // Direct responder replay does not pass NSApp's local event
                // monitor. Use the same route and stop after its first delivery.
                if type == .keyDown {
                    let handled: Bool
                    if let documents {
                        handled = WorkspaceDocumentKeyboardRouting.performShortcut(event, in: window, documents: documents)
                    } else {
                        handled = WorkspaceKeyboardRouting.performShortcut(event, in: window, store: store)
                    }
                    if handled { continue }
                }
                if type == .keyDown, modifiers.contains(.command),
                   window.performKeyEquivalent(with: event) ||
                    NSApp.mainMenu?.performKeyEquivalent(with: event) == true { continue }
                if let editor = window.firstResponder as? NSTextView {
                    if type == .keyDown { editor.keyDown(with: event) } else { editor.keyUp(with: event) }
                } else if let canvas, window.firstResponder === canvas {
                    if type == .keyDown { canvas.keyDown(with: event) } else { canvas.keyUp(with: event) }
                } else { window.sendEvent(event) }
            }
        case "type":
            let string = try arg(1)
            guard let editor = window.firstResponder as? NSTextView, editor.isEditable else {
                throw error("No active native text editor")
            }
            editor.insertText(string, replacementRange: editor.selectedRange())
        case "click":
            guard let canvas, let point = canvas.canvasPoint(for: try find(try arg(1))),
                  canvas.bounds.contains(point) else { throw error("Topic not visible in canvas") }
            let count = args.contains("double") ? 2 : 1
            let modifiers = try flags(args.count > 2 ? args[2] : "")
            try requireExposed(point, on: canvas, in: window)
            try pointer(.leftMouseDown, point, canvas, modifiers, count)
            try pointer(.leftMouseUp, point, canvas, modifiers, count)
        case "drag":
            guard let canvas, let start = canvas.canvasPoint(for: try find(try arg(1))),
                  canvas.bounds.contains(start) else { throw error("Source not visible") }
            let target = try arg(2)
            let end: CGPoint
            if target == "floating" { end = CGPoint(x: canvas.bounds.maxX - 24, y: canvas.bounds.maxY - 24) }
            else {
                guard let point = canvas.canvasPoint(for: try find(target)), canvas.bounds.contains(point) else {
                    throw error("Target not visible")
                }
                end = point
            }
            let points = (0...12).map { index in
                let fraction = CGFloat(index) / 12
                return CGPoint(x: start.x + (end.x - start.x) * fraction,
                               y: start.y + (end.y - start.y) * fraction)
            }
            // Validate the complete route before beginning a drag, so a covered
            // endpoint cannot leave a partially mutated or captured canvas.
            for point in points { try requireExposed(point, on: canvas, in: window) }
            try pointer(.leftMouseDown, start, canvas)
            for point in points.dropFirst() { try pointer(.leftMouseDragged, point, canvas) }
            try pointer(.leftMouseUp, end, canvas)
        default: throw error("Unknown gesture: " + command)
        }
    }

    static func capture(_ url: URL) throws {
        let window = try Self.window()
        guard let view = window.contentView else { throw error("No content view") }
        view.layoutSubtreeIfNeeded()
        // Capture the requested terminal geometry, never an arbitrary display
        // link frame. This does not run a timer, activate or refocus the window.
        func settleCanvases(in view: NSView) {
            if let canvas = view as? MapCanvas { canvas.settleAnimations() }
            for child in view.subviews { settleCanvases(in: child) }
        }
        settleCanvases(in: view)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw error("Cannot capture window")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw error("PNG encoding failed") }
        try png.write(to: url, options: .atomic)
    }
}
