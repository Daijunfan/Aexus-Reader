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

// Observed document identity, editing, camera and undo state for replay assertions.
extension UISnapshotDocumentActions {
    static func digest(_ workbook: Workbook) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return SHA256.hash(data: try encoder.encode(workbook))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func nativeInput(in window: NSWindow, store: MindStore?) -> [String: Any] {
        let responder = window.firstResponder
        let editor = WorkspaceInputCommit.activeTextEditor(in: window, store: store)
        let marked = editor?.hasMarkedText() ?? false
        var result: [String: Any] = [
            "hasMarkedText": marked, "isEditable": editor?.isEditable ?? false,
            "isFieldEditor": editor?.isFieldEditor ?? false,
            "editorWindowMatchesHost": editor?.window === window,
            "draft": NSNull(), "markedRange": NSNull(), "selectedRange": NSNull()
        ]
        result["firstResponderIdentity"] = responder.map {
            String(describing: ObjectIdentifier($0)) as Any
        } ?? NSNull()
        result["firstResponderClass"] = responder.map {
            String(reflecting: type(of: $0)) as Any
        } ?? NSNull()
        result["editorIdentity"] = editor.map {
            String(describing: ObjectIdentifier($0)) as Any
        } ?? NSNull()
        result["editorClass"] = editor.map { String(reflecting: type(of: $0)) as Any } ?? NSNull()
        result["editingID"] = (store?.editingID).map { $0.uuidString as Any } ?? NSNull()
        if let editor {
            result["draft"] = editor.string
            let selection = editor.selectedRange()
            result["selectedRange"] = ["location": selection.location, "length": selection.length]
            if marked {
                let range = editor.markedRange()
                result["markedRange"] = ["location": range.location, "length": range.length]
            }
        }
        return result
    }

    static func state(documents: WorkspaceDocuments, host: NSView,
                      recorder: SnapshotGeometryRecorder) throws -> [String: Any] {
        let window = try hiddenWindow(host: host, phase: "document state")
        let app = NSApplication.shared
        var records: [[String: Any]] = []
        for document in documents.documents {
            let store = document.store
            guard store.zoom.isFinite else { throw failure("A document has a nonfinite zoom") }
            var item: [String: Any] = [
                "id": document.id.uuidString, "title": document.title,
                "storeIdentity": String(describing: ObjectIdentifier(store)),
                "workbookSHA256": try digest(store.workbook),
                "dirty": store.isDirty, "revision": store.revision, "savedRevision": store.savedRevision,
                "canUndo": store.canUndo, "canRedo": store.canRedo,
                "selection": store.selection.map(\.uuidString).sorted(),
                "sheetIndex": store.sheetIndex, "sheetCount": store.workbook.sheets.count,
                "topicCount": store.sheet.allTopics.count, "selectedTitle": store.selectedTopic?.title ?? "",
                "zoom": store.zoom, "query": store.query, "focused": store.focusID != nil,
                "fitRequest": store.fitRequest, "mode": store.workspaceMode,
                "editing": store.editingID != nil, "minimap": store.showMinimap
            ]
            item["filePath"] = store.fileURL.map { $0.path as Any } ?? NSNull()
            item["selectedID"] = store.selectedID.map { $0.uuidString as Any } ?? NSNull()
            item["focusID"] = store.focusID.map { $0.uuidString as Any } ?? NSNull()
            item["editingID"] = store.editingID.map { $0.uuidString as Any } ?? NSNull()
            records.append(item)
        }
        let canvas = documents.activeStore.flatMap {
            attachedCanvas(in: host, store: $0, window: window)
        }
        let motion = canvas?.snapshotMotionState() ?? [:]
        guard motion.values.allSatisfy(\.isFinite) else {
            throw failure("The active canvas has nonfinite motion diagnostics")
        }
        let named = recorder.frames.filter { _, rect in
            rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite &&
                rect.width > 0 && rect.height > 0 && rect.intersects(host.bounds)
        }.mapValues(frame)
        var result: [String: Any] = [
            "documents": records, "documentCount": records.count,
            "home": documents.isHome, "homeSection": documents.homeSection,
            "namedElements": named, "canvasMotion": motion, "canvasPresent": canvas != nil,
            "nativeInput": nativeInput(in: window, store: documents.activeStore),
            "visibleWindowCount": app.windows.filter(\.isVisible).count,
            "windowCount": app.windows.count,
            "windowClasses": app.windows.map { String(describing: type(of: $0)) }.sorted(),
            "activationPolicy": "prohibited", "windowVisible": false
        ]
        result["windowAlive"] = host.window === window && window.contentView?.window === window
        do {
            let native = try inspectNativeHome(host: host, recorder: recorder)
            result["nativeWindow"] = native
            result["nativeChrome"] = native["nativeChrome"] as? Bool ?? false
            result["homeVisible"] = native["homeFullyVisible"] as? Bool ?? false
            result["homeHittable"] = native["homeHittable"] as? Bool ?? false
        } catch {
            // Missing geometry is unknown/failed evidence, never a successful
            // visibility claim. The mandatory capture gate reports the error.
            result["nativeWindow"] = ["passed": false, "error": error.localizedDescription]
            result["nativeChrome"] = false
            result["homeVisible"] = false
            result["homeHittable"] = false
        }
        result["activeID"] = documents.activeID.map { $0.uuidString as Any } ?? NSNull()
        result["canvasIdentity"] = canvas.map { String(describing: ObjectIdentifier($0)) as Any } ?? NSNull()
        result["canvasBounds"] = NSNull()
        if let canvas {
            var rect = canvas.convert(canvas.bounds, to: host)
            if !host.isFlipped {
                rect.origin.y = host.bounds.minY + host.bounds.maxY - rect.maxY
            }
            guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else {
                throw failure("The active canvas has nonfinite host bounds")
            }
            result["canvasBounds"] = frame(rect)
        }
        result["errorDescription"] = documents.errorDescription.map { $0 as Any } ?? NSNull()
        return result
    }


}
