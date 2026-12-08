import AppKit
import Foundation
import CoreFoundation
import MindMapCore
import MindMapCodec
import MindMapCanvas
import MindMapUI

/// A local responder replay for the never-ordered snapshot window. These events
/// are delivered directly to AppKit responders, never posted to the user's session.
/// This exercises native handlers, not a hardware display or an operating-system IME.
@MainActor enum UISnapshotActions {
    /// Compare a copied branch's links in the source branch's identity space.
    /// Keep unmapped/external text literal: an unremapped link to an original
    /// topic must not accidentally equal the remapped copied destination.
    private static func subtreeLinkKey(_ raw: String?, ids: [UUID: UUID],
                                       foreignIDs: [String: UUID]) -> String? {
        guard let raw else { return nil }
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.lowercased().hasPrefix("xmind:#") else { return "literal:" + raw }
        let encoded = String(link.dropFirst(7))
        let reference = encoded.removingPercentEncoding ?? encoded
        guard let target = UUID(uuidString: reference).flatMap({ ids[$0] }) ?? foreignIDs[reference] else {
            return "literal:" + raw
        }
        return "topic:" + target.uuidString
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "AexusMind.UISnapshotActions", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func canvas(in view: NSView) -> MapCanvas? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let canvas = view as? MapCanvas {
            guard canvas.window != nil, let store = canvas.store,
                  store.workspaceMode == canvas.workspaceRole.rawValue
                    || (store.workspaceMode == "code" && canvas.workspaceRole == .map) else { return nil }
            return canvas
        }
        for child in view.subviews {
            if let canvas = canvas(in: child) { return canvas }
        }
        return nil
    }

    static func run(path: String, host: NSView, store: MindStore,
                    renderQoS: UISnapshotRenderQoS = .inherited) throws -> [String: Any] {
        guard NSApplication.shared.activationPolicy() == .prohibited,
              let window = host.window, !window.isVisible else {
            throw failure("Action replay requires a hidden window and prohibited activation policy")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let object = try JSONSerialization.jsonObject(with: data)
        let steps: [[String: Any]]
        if let array = object as? [[String: Any]] { steps = array }
        else if let document = object as? [String: Any],
                let array = document["steps"] as? [[String: Any]] {
            guard document["version"] == nil || (document["version"] as? Int) == 1 else {
                throw failure("Unsupported action document version")
            }
            steps = array
        } else { throw failure("Expected an action array or {version:1, steps:[...]}") }
        return try run(steps: steps, host: host, store: store, renderQoS: renderQoS)
    }

    /// The document-shell replay resolves the current store and canvas before
    /// each native batch, so tab switches never reuse a detached responder.
    static func run(steps: [[String: Any]], host: NSView, store: MindStore,
                    renderQoS: UISnapshotRenderQoS = .inherited) throws -> [String: Any] {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited,
              let window = host.window, !window.isVisible,
              app.windows.allSatisfy({ !$0.isVisible }),
              window.attachedSheet == nil, app.modalWindow == nil else {
            throw failure("Action replay requires prohibited activation and no visible windows or dialogs")
        }
        guard !steps.isEmpty, steps.count <= 1_000 else {
            throw failure("Action replay requires 1...1000 steps")
        }
        guard let canvas = canvas(in: host), canvas.store === store else {
            throw failure("This scene has no active native canvas for the requested document")
        }
        var references: [String: UUID] = [:]
        var rememberedPoints: [String: CGPoint] = [:]
        var reports: [[String: Any]] = []
        var assertionCount = 0
        var motionSampling = false
        var heldPointer: (point: CGPoint, modifiers: NSEvent.ModifierFlags)?
        weak var lastSampledEditor: NSTextView?
        var sampledEditorIdentity = 0
        defer { if motionSampling { canvas.setSnapshotMotionSampling(false) } }
        // Canvas copy/paste is scoped to this private pasteboard. The general
        // pasteboard is never read, replaced, or restored over concurrent user work.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("AexusMind.UISnapshot." + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }

        func resolve(_ value: String) throws -> UUID {
            if value == "root" { return store.sheet.root.id }
            if value == "selected", let id = store.selectedID { return id }
            if value.hasPrefix("$"), let id = references[String(value.dropFirst())], store.sheet.find(id) != nil { return id }
            if let id = UUID(uuidString: value), store.sheet.find(id) != nil { return id }
            let candidates = store.sheet.allTopics.filter { $0.title == value }
            guard candidates.count == 1 else { throw failure("Topic not found or ambiguous: " + value) }
            return candidates[0].id
        }
        func string(_ step: [String: Any], _ key: String) throws -> String {
            guard let value = step[key] as? String else { throw failure("Missing string: " + key) }
            return value
        }
        func number(_ step: [String: Any], _ key: String, default fallback: Double? = nil) throws -> Double {
            guard let value = (step[key] as? NSNumber)?.doubleValue ?? fallback, value.isFinite else {
                throw failure("Expected finite number: " + key)
            }
            return value
        }
        func modifiers(_ step: [String: Any]) throws -> NSEvent.ModifierFlags {
            let tokens: [String]
            if let list = step["modifiers"] as? [String] { tokens = list }
            else if let raw = step["modifiers"] as? String { tokens = raw.split(separator: ",").map(String.init) }
            else if step["modifiers"] == nil { tokens = [] }
            else { throw failure("modifiers must be a string array or comma-separated string") }
            var result: NSEvent.ModifierFlags = []
            for token in tokens {
                switch token.lowercased() {
                case "cmd", "command": result.insert(.command)
                case "shift": result.insert(.shift)
                case "opt", "option": result.insert(.option)
                case "ctrl", "control": result.insert(.control)
                default: throw failure("Unknown modifier: " + token)
                }
            }
            return result
        }
        func point(_ step: [String: Any], topicKey: String = "topic", pointKey: String = "point") throws -> CGPoint {
            if let ref = step[topicKey] as? String {
                let id = try resolve(ref)
                guard let center = canvas.canvasPoint(for: id) else { throw failure("Topic is not visible: " + ref) }
                return center
            }
            if let coordinates = step[pointKey] as? [Double], coordinates.count == 2,
               coordinates.allSatisfy(\.isFinite) {
                let result = CGPoint(x: coordinates[0], y: coordinates[1])
                guard canvas.bounds.contains(result) else { throw failure("Point lies outside canvas bounds") }
                return result
            }
            if let coordinates = step["relative"] as? [Double], coordinates.count == 2,
               coordinates.allSatisfy({ $0.isFinite && (0...1).contains($0) }) {
                return CGPoint(x: canvas.bounds.minX + canvas.bounds.width * coordinates[0],
                               y: canvas.bounds.minY + canvas.bounds.height * coordinates[1])
            }
            return CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        }
        func pointer(_ type: NSEvent.EventType, at point: CGPoint, modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) throws {
            guard let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
                                                modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw failure("Could not create native pointer event")
            }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            case .leftMouseUp: canvas.mouseUp(with: event)
            default: throw failure("Unsupported pointer event")
            }
        }
        func editor() throws -> NSTextView {
            guard store.editingID != nil, let text = window.firstResponder as? NSTextView,
                  text.isDescendant(of: canvas) else { throw failure("No active native canvas text editor") }
            return text
        }
        func settle(refreshCanvas: Bool = true) throws {
            if refreshCanvas { canvas.refresh() }
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            }
            guard !window.isVisible, app.activationPolicy() == .prohibited,
                  app.windows.allSatisfy({ !$0.isVisible }),
                  window.attachedSheet == nil, app.modalWindow == nil else {
                throw failure("Offscreen invariant violated during action replay")
            }
        }
        func captureMotion(_ step: [String: Any]) throws -> [String: Any] {
            guard motionSampling else { throw failure("motion-sample requires motion-begin") }
            let elapsed = try number(step, "time")
            let scaleValue = try number(step, "scale", default: 2)
            guard (0...60).contains(elapsed), let scale = Int(exactly: scaleValue),
                  (1...3).contains(scale) else {
                throw failure("Motion time must be 0...60 seconds and scale must be 1...3")
            }
            let destination = URL(fileURLWithPath: try string(step, "path")).standardizedFileURL
            let geometry = destination.deletingPathExtension().appendingPathExtension("json")
            guard destination.pathExtension.lowercased() == "png",
                  !FileManager.default.fileExists(atPath: destination.path),
                  !FileManager.default.fileExists(atPath: geometry.path) else {
                throw failure("Motion capture requires a new PNG and companion JSON path")
            }
            let start = ContinuousClock.now
            guard canvas.sampleSnapshotMotion(at: elapsed) else {
                throw failure("Motion samples must use a nondecreasing clock in a hidden host")
            }
            let updateDuration = start.duration(to: .now)
            let updateMilliseconds = Double(updateDuration.components.seconds) * 1000 +
                Double(updateDuration.components.attoseconds) / 1e15
            host.layoutSubtreeIfNeeded()
            let width = Int((host.bounds.width * CGFloat(scale)).rounded(.up))
            let height = Int((host.bounds.height * CGFloat(scale)).rounded(.up))
            guard width > 0, height > 0, width <= 12288, height <= 6480,
                  width * height <= 60_000_000,
                  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw failure("Motion capture exceeds the bitmap pixel budget")
            }
            bitmap.size = host.bounds.size
            let captureStart = ContinuousClock.now
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let captureDuration = captureStart.duration(to: .now)
            let captureMilliseconds = Double(captureDuration.components.seconds) * 1000 +
                Double(captureDuration.components.attoseconds) / 1e15
            guard !window.isVisible, app.activationPolicy() == .prohibited,
                  app.windows.allSatisfy({ !$0.isVisible }),
                  window.attachedSheet == nil, app.modalWindow == nil,
                  let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty else {
                throw failure("Motion capture violated the offscreen invariant or failed to encode")
            }
            let motion = canvas.snapshotMotionState()
            guard motion.values.allSatisfy(\.isFinite),
                  motion["manualSampling"] == 1, motion["displayLinkRunning"] == 0,
                  motion["sampleTime"] == elapsed else {
                throw failure("Motion capture lost its deterministic production clock")
            }
            let localTopicFrames = canvas.snapshotTopicFrames()
            let canvasFrames = localTopicFrames.map { entry -> [String: Any] in
                let (id, frame) = entry
                return ["id": id.uuidString,
                        "bounds": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]]
            }.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
            let frames = localTopicFrames.map { entry -> [String: Any] in
                let (id, frame) = entry
                let converted = canvas.convert(frame, to: host)
                let r = host.isFlipped ? converted :
                    CGRect(x: converted.minX, y: host.bounds.maxY - converted.maxY,
                           width: converted.width, height: converted.height)
                return ["id": id.uuidString,
                        "bounds": ["x": r.minX, "y": r.minY, "width": r.width, "height": r.height]]
            }.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
            let selectedCenter = store.selectedID.flatMap { canvas.canvasPoint(for: $0) }
            let selectedAnchor = selectedCenter.flatMap { canvas.bounds.insetBy(dx: 20, dy: 20).contains($0) ? $0 : nil }
            var report: [String: Any] = [
                "kind": "production canvas interpolation sampled with a manual clock; not physical display FPS",
                "time": elapsed, "scale": scale, "pixelWidth": width, "pixelHeight": height,
                "width": host.bounds.width, "height": host.bounds.height,
                "png": destination.path, "geometry": geometry.path,
                "windowVisible": window.isVisible, "activationPolicy": "prohibited",
                "coordinateSpace": "top-left host logical points", "topics": frames,
                "decorationCoordinateSpace": "canvas-local logical points", "canvasTopics": canvasFrames,
                "decorations": canvas.snapshotMotionDecorations(),
                "motion": motion, "topicCount": store.sheet.allTopics.count,
                "canvasWidth": canvas.bounds.width, "canvasHeight": canvas.bounds.height,
                "commandAnchorX": selectedAnchor?.x ?? canvas.bounds.midX,
                "commandAnchorY": selectedAnchor?.y ?? canvas.bounds.midY,
                "appearance": host.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light",
                "updateMilliseconds": updateMilliseconds, "captureMilliseconds": captureMilliseconds,
                "timingScope": "update: production interpolator and scene refresh; capture: complete host CPU bitmap; excludes compositor"
            ]
            if let id = store.editingID {
                let field = try editor()
                if lastSampledEditor !== field {
                    sampledEditorIdentity += 1
                    lastSampledEditor = field
                }
                let selection = field.selectedRange()
                var inline: [String: Any] = [
                    "identity": sampledEditorIdentity,
                    "topic": id.uuidString, "text": field.string,
                    "textUTF16Count": (field.string as NSString).length,
                    "hasMarkedText": field.hasMarkedText(),
                    "selection": ["location": selection.location, "length": selection.length],
                    "modelTitle": store.sheet.find(id)?.title ?? "",
                    "revision": store.revision
                ]
                if field.hasMarkedText() {
                    let range = field.markedRange()
                    inline["markedRange"] = ["location": range.location, "length": range.length]
                }
                report["inlineEditor"] = inline
            }
            try data.write(to: destination, options: .atomic)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: geometry, options: .atomic)
            return report
        }
        func state() -> [String: Any] {
            ["motion": motionSampling ? canvas.snapshotMotionState() : [:],
             "revision": store.revision, "topicCount": store.sheet.allTopics.count,
             "visibleTopicCount": canvas.snapshotTopicFrames().count,
             "selection": store.selection.map(\.uuidString).sorted(),
             "editing": store.editingID != nil, "zoom": store.zoom,
             "relationshipCount": store.sheet.relationships.count,
             "boundaryCount": store.sheet.boundaries.count, "summaryCount": store.sheet.summaries.count,
             "boundaryStyles": store.sheet.boundaries.map { $0.lineStyle ?? "dashed" },
             "floatingCount": store.sheet.floating.count,
             "canUndo": store.canUndo, "canRedo": store.canRedo]
        }
        func check(_ condition: Bool, _ message: String) throws {
            assertionCount += 1
            guard condition else { throw failure("Assertion failed: " + message) }
        }
        func validateExpectations(_ step: [String: Any], allowStepMetadata: Bool = false) throws {
            let integerKeys: Set<String> = ["topicCount", "visibleTopicCount", "relationshipCount", "boundaryCount", "summaryCount", "floatingCount", "selectionCount", "childCount"]
            let booleanKeys: Set<String> = ["editing", "canUndo", "canRedo", "marked", "annotationsValid", "idsUnique", "floating", "collapsed", "visible", "selected"]
            let numberKeys: Set<String> = ["zoom", "zoomMin", "zoomMax", "imageAspect", "tolerance"]
            let stringKeys: Set<String> = ["editorText", "topic", "title", "parent", "pointFrom", "sameSubtreeAs", "disjointFrom"]
            let arrayKeys: Set<String> = ["selection", "children", "boundaryStyles", "boundaryStylesWithin"]
            let allowed = integerKeys.union(booleanKeys).union(numberKeys).union(stringKeys).union(arrayKeys)
                .union(["imageSize", "delta", "annotationsWithin"])
            let metadata: Set<String> = allowStepMetadata ? ["action", "remember", "rememberPoint", "expect", "expectRevisionDelta", "label"] : []
            let unknown = Set(step.keys).subtracting(allowed.union(metadata))
            guard unknown.isEmpty else { throw failure("Unknown expectation key: " + unknown.sorted().joined(separator: ", ")) }
            guard !Set(step.keys).intersection(allowed).isEmpty else { throw failure("Empty assertion") }
            for key in integerKeys where step[key] != nil {
                guard let value = step[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), Int(exactly: value.doubleValue) != nil else {
                    throw failure("Expected integer assertion: " + key)
                }
            }
            for key in booleanKeys where step[key] != nil {
                guard let value = step[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw failure("Expected Boolean assertion: " + key) }
            }
            for key in numberKeys where step[key] != nil {
                guard let value = step[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { throw failure("Expected finite numeric assertion: " + key) }
            }
            for key in stringKeys where step[key] != nil {
                guard step[key] is String else { throw failure("Expected string assertion: " + key) }
            }
            for key in arrayKeys where step[key] != nil {
                guard step[key] is [String] else { throw failure("Expected string array assertion: " + key) }
            }
            for key in ["boundaryStyles", "boundaryStylesWithin"] {
                if let styles = step[key] as? [String] {
                    guard styles.allSatisfy({ ["solid", "dashed", "dotted"].contains($0) }) else {
                        throw failure("Boundary style assertions accept only solid, dashed or dotted: " + key)
                    }
                }
            }
            for key in ["imageSize", "delta"] where step[key] != nil {
                guard let values = step[key] as? [Double], values.count == 2, values.allSatisfy(\.isFinite) else { throw failure("Expected two finite assertion coordinates: " + key) }
            }
            if let raw = step["annotationsWithin"] {
                guard let counts = raw as? [String: Any], !counts.isEmpty,
                      Set(counts.keys).isSubset(of: ["relationships", "boundaries", "summaries"]) else {
                    throw failure("Unknown or malformed annotation-membership assertion")
                }
                for value in counts.values {
                    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                          number.doubleValue.isFinite, let count = Int(exactly: number.doubleValue), count >= 0 else {
                        throw failure("Annotation-membership counts must be nonnegative integers")
                    }
                }
            }
            let topicKeys: Set<String> = ["title", "childCount", "imageSize", "imageAspect", "parent", "floating", "collapsed", "visible", "selected", "children", "pointFrom", "annotationsWithin", "boundaryStylesWithin", "sameSubtreeAs", "disjointFrom"]
            if !Set(step.keys).intersection(topicKeys).isEmpty, step["topic"] == nil { throw failure("Topic-specific assertion requires topic") }
            if step["delta"] != nil || step["tolerance"] != nil {
                guard step["pointFrom"] != nil else { throw failure("Coordinate assertion requires pointFrom") }
            }
        }
        func assertions(_ step: [String: Any], allowStepMetadata: Bool = false) throws {
            try validateExpectations(step, allowStepMetadata: allowStepMetadata)
            let snapshot = state()
            for key in ["topicCount", "visibleTopicCount", "relationshipCount", "boundaryCount", "summaryCount", "floatingCount"] {
                if let expected = step[key] as? Int { try check((snapshot[key] as? Int) == expected, "\(key) expected \(expected), received \(snapshot[key] ?? "nil")") }
            }
            if let count = step["selectionCount"] as? Int { try check(store.selection.count == count, "selectionCount expected \(count), received \(store.selection.count)") }
            for key in ["editing", "canUndo", "canRedo"] {
                if let expected = step[key] as? Bool { try check((snapshot[key] as? Bool) == expected, "\(key) expected \(expected)") }
            }
            if let expected = step["zoom"] as? Double { try check(abs(store.zoom - expected) <= 0.0001, "zoom expected \(expected), received \(store.zoom)") }
            if let minimum = step["zoomMin"] as? Double { try check(store.zoom >= minimum, "zoom below \(minimum)") }
            if let maximum = step["zoomMax"] as? Double { try check(store.zoom <= maximum, "zoom above \(maximum)") }
            if let text = step["editorText"] as? String { try check(try editor().string == text, "editorText did not match") }
            if let marked = step["marked"] as? Bool { try check(try editor().hasMarkedText() == marked, "marked-text state did not match") }
            if let selection = step["selection"] as? [String] { try check(store.selection == Set(try selection.map(resolve)), "selection did not match") }
            if let expected = step["boundaryStyles"] as? [String] {
                // Exact sheet order and count; [] asserts there are no boundaries.
                // A legacy nil style renders as dashed.
                let actual = store.sheet.boundaries.map { $0.lineStyle ?? "dashed" }
                try check(actual == expected, "boundaryStyles expected \(expected), received \(actual)")
            }
            if let expected = step["annotationsValid"] as? Bool {
                let ids = Set(store.sheet.allTopics.map(\.id))
                let validRelationships = store.sheet.relationships.allSatisfy { ids.contains($0.source) && ids.contains($0.target) }
                let validBoundaries = store.sheet.boundaries.allSatisfy { !$0.topics.isEmpty && Set($0.topics).isSubset(of: ids) }
                let validSummaries = store.sheet.summaries.allSatisfy { !$0.topics.isEmpty && Set($0.topics).isSubset(of: ids) }
                try check((validRelationships && validBoundaries && validSummaries) == expected, "annotation validity did not match")
            }
            if let expected = step["idsUnique"] as? Bool {
                let ids = store.sheet.allTopics.map(\.id)
                try check((Set(ids).count == ids.count) == expected, "topic ID uniqueness did not match")
            }
            if let ref = step["topic"] as? String {
                let id = try resolve(ref)
                let resolvedTopic = store.sheet.find(id)
                // A topic-only assertion proves existence and is counted as such.
                try check(resolvedTopic != nil, "Missing assertion topic: " + ref)
                guard let topic = resolvedTopic else { throw failure("Missing assertion topic") }
                if let title = step["title"] as? String { try check(topic.title == title, "topic title expected \(title), received \(topic.title)") }
                if let count = step["childCount"] as? Int { try check(topic.children.count == count, "childCount expected \(count), received \(topic.children.count)") }
                if let expected = step["imageSize"] as? [Double] {
                    guard expected.count == 2, expected.allSatisfy(\.isFinite), let size = topic.imageDisplaySize else { throw failure("Invalid expected image size or topic has no image") }
                    try check(abs(size.width - expected[0]) < 0.01 && abs(size.height - expected[1]) < 0.01,
                              "image size expected \(expected), received \(size.width)x\(size.height)")
                }
                if let expected = step["imageAspect"] as? Double {
                    guard expected.isFinite, let size = topic.imageDisplaySize else { throw failure("Invalid expected image aspect or topic has no image") }
                    try check(abs(size.width / size.height - expected) < 0.000001, "image aspect ratio did not match")
                }
                if let parent = step["parent"] as? String { try check(store.sheet.parent(of: id) == resolve(parent), "parent did not match for \(ref)") }
                if let value = step["floating"] as? Bool { try check(store.sheet.floating.contains { $0.id == id } == value, "floating state did not match for \(ref)") }
                if let value = step["collapsed"] as? Bool { try check(topic.collapsed == value, "collapsed state did not match for \(ref)") }
                if let value = step["visible"] as? Bool { try check((canvas.canvasPoint(for: id) != nil) == value, "visibility did not match for \(ref)") }
                if let value = step["selected"] as? Bool { try check(store.selection.contains(id) == value, "selection state did not match for \(ref)") }
                if let children = step["children"] as? [String] { try check(topic.children.map(\.id) == children.map(resolve), "child order did not match for \(ref)") }
                if let name = step["pointFrom"] as? String {
                    guard let before = rememberedPoints[name], let after = canvas.canvasPoint(for: id) else { throw failure("Unknown remembered point or hidden topic") }
                    let delta = step["delta"] as? [Double] ?? [0, 0]
                    guard delta.count == 2, delta.allSatisfy(\.isFinite) else { throw failure("Invalid point delta") }
                    let tolerance = try number(step, "tolerance", default: 0.01)
                    try check(hypot(after.x - before.x - delta[0], after.y - before.y - delta[1]) <= tolerance, "screen point delta did not match for \(ref)")
                }
                if let expected = step["annotationsWithin"] as? [String: Int] {
                    let ids = Set(topic.flattened.map(\.id))
                    let counts = ["relationships": store.sheet.relationships.filter { ids.contains($0.source) && ids.contains($0.target) }.count,
                                  "boundaries": store.sheet.boundaries.filter { !$0.topics.isEmpty && Set($0.topics).isSubset(of: ids) }.count,
                                  "summaries": store.sheet.summaries.filter { !$0.topics.isEmpty && Set($0.topics).isSubset(of: ids) }.count]
                    for (kind, count) in expected { try check(counts[kind] == count, "\(kind) membership count did not match for \(ref)") }
                }
                if let expected = step["boundaryStylesWithin"] as? [String] {
                    // Keep sheet order, including only boundaries whose complete
                    // nonempty membership lies inside the requested subtree.
                    let ids = Set(topic.flattened.map(\.id))
                    let actual = store.sheet.boundaries.filter {
                        !$0.topics.isEmpty && Set($0.topics).isSubset(of: ids)
                    }.map { $0.lineStyle ?? "dashed" }
                    try check(actual == expected, "boundaryStylesWithin expected \(expected), received \(actual)")
                }
                if let original = step["sameSubtreeAs"] as? String {
                    guard let source = store.sheet.find(try resolve(original)) else { throw failure("Source branch missing") }
                    let actual = topic.flattened, expected = source.flattened
                    try check(actual.count == expected.count, "copied subtree size differs")
                    let actualIDs = actual.map(\.id), expectedIDs = expected.map(\.id)
                    try check(Set(actualIDs).count == actualIDs.count, "copied subtree contains duplicate topic IDs")
                    try check(Set(expectedIDs).count == expectedIDs.count, "source subtree contains duplicate topic IDs")
                    let ids = Dictionary(uniqueKeysWithValues: zip(actualIDs, expectedIDs))
                    let sourceIDs = Dictionary(uniqueKeysWithValues: expectedIDs.map { ($0, $0) })
                    var copiedForeignIDs: [String: UUID] = [:]
                    var sourceForeignIDs: [String: UUID] = [:]
                    for pair in zip(actual, expected) {
                        if let foreignID = pair.0.foreignID { copiedForeignIDs[foreignID] = pair.1.id }
                        if let foreignID = pair.1.foreignID { sourceForeignIDs[foreignID] = pair.1.id }
                    }
                    for pair in zip(actual, expected) {
                        var copy = pair.0, original = pair.1
                        try check(copy.children.count == original.children.count, "copied child count differs")
                        try check(Self.subtreeLinkKey(copy.link, ids: ids, foreignIDs: copiedForeignIDs) ==
                                  Self.subtreeLinkKey(original.link, ids: sourceIDs, foreignIDs: sourceForeignIDs),
                                  "copied topic link differs: \(original.title)")
                        copy.children = []; original.children = []
                        copy.id = original.id; copy.foreignID = nil; original.foreignID = nil
                        copy.position = nil; original.position = nil
                        copy.link = nil; original.link = nil
                        try check(copy == original, "copied topic content/style differs: \(original.title)")
                    }
                }
                if let other = step["disjointFrom"] as? String, let source = store.sheet.find(try resolve(other)) {
                    try check(Set(topic.flattened.map(\.id)).isDisjoint(with: source.flattened.map(\.id)), "copied branch shares topic IDs")
                }
            }
        }

        try TopicClipboard.withPasteboard(pasteboard) {
            for (index, step) in steps.enumerated() {
                do {
                    let action = try string(step, "action")
                    if let raw = step["expect"] {
                        guard let expected = raw as? [String: Any] else { throw failure("expect must be an assertion object") }
                        try validateExpectations(expected)
                    }
                    if action == "assert" { try validateExpectations(step, allowStepMetadata: true) }
                    if let raw = step["expectRevisionDelta"] {
                        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                              Int(exactly: value.doubleValue) != nil else { throw failure("expectRevisionDelta must be an integer") }
                    }
                    if ["commit-input", "save-workbook", "undo-editor-before-refresh"].contains(action) {
                        let common: Set<String> = ["action", "expect", "expectRevisionDelta", "remember", "rememberPoint", "label"]
                        let field = action == "commit-input" ? "result" : action == "save-workbook" ? "path" : "completion"
                        let allowed = common.union([field])
                        let unknown = Set(step.keys).subtracting(allowed)
                        guard unknown.isEmpty else { throw failure("Unknown " + action + " key: " + unknown.sorted().joined(separator: ", ")) }
                        if action == "commit-input" {
                            let result = try string(step, "result")
                            guard ["committed", "composition-refused"].contains(result) else { throw failure("commit-input result must be committed or composition-refused") }
                        }
                        if action == "undo-editor-before-refresh" {
                            let completion = try string(step, "completion")
                            guard ["focus-loss", "tab"].contains(completion) else { throw failure("undo-editor-before-refresh completion must be focus-loss or tab") }
                        }
                    }
                    if action == "hover" {
                        let allowed: Set<String> = ["action", "expect", "expectRevisionDelta", "remember",
                                                    "rememberPoint", "label", "topic", "point", "relative", "modifiers",
                                                    "damage", "damageRectCount"]
                        guard Set(step.keys).isSubset(of: allowed) else { throw failure("Unknown hover action field") }
                        if let raw = step["damage"] {
                            guard let expected = raw as? String,
                                  ["localized", "unchanged", "full"].contains(expected) else {
                                throw failure("Hover damage must be localized, unchanged or full")
                            }
                        }
                        if let raw = step["damageRectCount"] {
                            guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                                  value.doubleValue.isFinite, let count = Int(exactly: value.doubleValue), count >= 0,
                                  let damage = step["damage"] as? String, damage != "unchanged" else {
                                throw failure("damageRectCount requires a nonnegative integer and a changed hover damage expectation")
                            }
                        }
                        let locations = ["topic", "point", "relative"].filter { step[$0] != nil }
                        guard locations.count == 1 else { throw failure("Hover requires exactly one topic, point or relative location") }
                        if locations[0] == "topic" {
                            guard let reference = step["topic"] as? String,
                                  !reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                throw failure("Hover topic must be a nonempty reference")
                            }
                        } else {
                            guard let values = step[locations[0]] as? [NSNumber], values.count == 2,
                                  values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite }) else {
                                throw failure("Hover coordinates must contain exactly two finite numbers")
                            }
                            if locations[0] == "relative", !values.allSatisfy({ (0...1).contains($0.doubleValue) }) {
                                throw failure("Relative hover coordinates must be between zero and one")
                            }
                        }
                    }
                    if action.hasPrefix("motion-") || action == "pointer-up" {
                        let common: Set<String> = ["action", "expect", "expectRevisionDelta", "label"]
                        let fields: Set<String>
                        switch action {
                        case "motion-begin", "motion-end", "pointer-up": fields = []
                        case "motion-sample": fields = ["time", "path", "scale"]
                        case "motion-tick": fields = ["time", "draw"]
                        case "motion-change": fields = ["property", "value", "topic"]
                        default: throw failure("Unknown motion action: " + action)
                        }
                        guard Set(step.keys).isSubset(of: common.union(fields)) else {
                            throw failure("Unknown motion action field")
                        }
                        if action == "motion-sample" || action == "motion-tick" {
                            guard let time = step["time"] as? NSNumber,
                                  CFGetTypeID(time) != CFBooleanGetTypeID(), time.doubleValue.isFinite else {
                                throw failure("Motion time requires a finite number")
                            }
                            if let raw = step["scale"] {
                                guard let scale = raw as? NSNumber,
                                      CFGetTypeID(scale) != CFBooleanGetTypeID(),
                                      Int(exactly: scale.doubleValue) != nil else {
                                    throw failure("Motion scale requires an integer")
                                }
                            }
                            if let raw = step["draw"] {
                                guard let value = raw as? NSNumber,
                                      CFGetTypeID(value) == CFBooleanGetTypeID() else {
                                    throw failure("Motion tick draw requires a Boolean")
                                }
                            }
                        }
                    }
                    let before = state()
                    var detail: [String: Any] = [:]
                    switch action {
                    case "motion-begin":
                        guard !motionSampling, heldPointer == nil,
                              canvas.setSnapshotMotionSampling(true) else {
                            throw failure("Could not begin hidden motion sampling; active sampling or Reduce Motion may prevent it")
                        }
                        motionSampling = true
                        detail["kind"] = "manual clock for the actual production canvas, no display link"
                        detail["decorationCoordinateSpace"] = "canvas-local logical points"
                        detail["decorations"] = canvas.snapshotMotionDecorations()
                    case "motion-end":
                        guard motionSampling, heldPointer == nil else {
                            throw failure("motion-end requires active sampling and a released pointer")
                        }
                        canvas.setSnapshotMotionSampling(false)
                        motionSampling = false
                    case "motion-sample":
                        detail = try captureMotion(step)
                    case "motion-tick":
                        guard motionSampling else { throw failure("motion-tick requires motion-begin") }
                        let elapsed = try number(step, "time")
                        let qosObservation = try renderQoS.withFrameWork {
                            let start = ContinuousClock.now
                            guard (0...60).contains(elapsed), canvas.sampleSnapshotMotion(at: elapsed) else {
                                throw failure("Invalid or decreasing motion-tick time")
                            }
                            let duration = start.duration(to: .now)
                            let updateMilliseconds = Double(duration.components.seconds) * 1000 +
                                Double(duration.components.attoseconds) / 1e15
                            let presentation = canvas.snapshotMotionState()
                            detail = ["time": elapsed, "motion": presentation,
                                      "updateMilliseconds": updateMilliseconds,
                                      "kind": "production scene update CPU duration without raster capture"]
                            if step["draw"] as? Bool == true {
                                let revision = store.revision
                                // One first draw of this newly sampled scene catches
                                // geometry work deferred into painting. No warmup,
                                // pan, scene refresh, settling or PNG capture occurs.
                                let render = canvas.snapshotRenderBenchmark(frames: 1, scale: 2, currentFrameOnly: true)
                                let afterDraw = canvas.snapshotMotionState()
                                let preserved = ["sampleTime", "manualSampling", "displayLinkRunning",
                                                 "cameraAnimating", "layoutAnimating", "presentationScale", "targetScale",
                                                 "cameraTranslationX", "cameraTranslationY", "retiringNodeCount",
                                                 "retiringEdgeCount", "retiringDecorationCount", "enteringNodeCount",
                                                 "enteringEdgeCount", "enteringDecorationCount"]
                                guard render["failureCode"] == 0, render["currentFrameOnly"] == 1,
                                      render["totalMeasuredFrames"] == 1, render["warmupFramesPerScenario"] == 0,
                                      render["backingScale"] == 2, render["panAmplitudeXPoints"] == 0,
                                      render["panAmplitudeYPoints"] == 0,
                                      let drawMilliseconds = render["stationaryP50Milliseconds"], drawMilliseconds >= 0,
                                      render.values.allSatisfy(\.isFinite), afterDraw.values.allSatisfy(\.isFinite),
                                      preserved.allSatisfy({ presentation[$0] == afterDraw[$0] }),
                                      revision == store.revision, !window.isVisible,
                                      app.activationPolicy() == .prohibited,
                                      app.windows.allSatisfy({ !$0.isVisible && $0.attachedSheet == nil }),
                                      app.modalWindow == nil else {
                                    throw failure("Current-frame draw failed or changed the sampled production presentation")
                                }
                                detail["draw"] = render
                                detail["motionAfterDraw"] = afterDraw
                                detail["drawPreservedPresentation"] = true
                                detail["drawMilliseconds"] = drawMilliseconds
                                detail["updateAndDrawMilliseconds"] = updateMilliseconds + drawMilliseconds
                                detail["kind"] = "production scene update plus one actual current-frame 2x canvas draw, no warmup or pan"
                                detail["timingScope"] = "update and draw measured separately; includes lazy geometry in draw; excludes bitmap allocation, chrome/subviews, PNG encoding and compositor"
                            }
                            // Observe the hidden host only after both measured intervals.
                            // This does not request an activity or change thread scheduling.
                            let processInfo = ProcessInfo.processInfo
                            let schedulingDiagnostics: [String: Any] = [
                                "isMainThread": Thread.isMainThread,
                                "threadQualityOfServiceRawValue": Thread.current.qualityOfService.rawValue,
                                "isLowPowerModeEnabled": processInfo.isLowPowerModeEnabled,
                                "thermalStateRawValue": processInfo.thermalState.rawValue
                            ]
                            detail["schedulingDiagnostics"] = schedulingDiagnostics
                        }
                        detail["renderQoS"] = qosObservation
                    case "motion-change":
                        guard motionSampling else { throw failure("motion-change requires motion-begin") }
                        let property = try string(step, "property")
                        switch property {
                        case "skeleton", "branch-skeleton":
                            guard let skeleton = Skeleton(rawValue: try string(step, "value")) else {
                                throw failure("Unknown motion structure")
                            }
                            if property == "branch-skeleton" {
                                let id = try resolve(try string(step, "topic"))
                                guard id != store.sheet.root.id else { throw failure("Branch structure needs a nonroot topic") }
                                store.select(id)
                                store.setBranchSkeleton(skeleton)
                            } else { store.setMapSkeleton(skeleton) }
                        case "compact", "auto-balance":
                            guard let value = step["value"] as? NSNumber,
                                  CFGetTypeID(value) == CFBooleanGetTypeID() else {
                                throw failure("Motion layout options require Boolean values")
                            }
                            store.modifySheet {
                                if property == "compact" { $0.options.compact = value.boolValue }
                                else { $0.options.autoBalance = value.boolValue }
                            }
                        case "filter": store.query = try string(step, "value")
                        case "focus":
                            let value = try string(step, "value")
                            if value == "none" { store.focusID = nil }
                            else { store.focusID = try resolve(value) }
                        default: throw failure("Unsupported production motion property")
                        }
                        detail["kind"] = "production store command; not a physical inspector or button click"
                        detail["property"] = property
                    case "pointer-up":
                        guard let held = heldPointer else { throw failure("No held drag pointer to release") }
                        try pointer(.leftMouseUp, at: held.point, modifiers: held.modifiers)
                        heldPointer = nil
                    case "hover":
                        let p = try point(step), flags = try modifiers(step)
                        guard canvas.bounds.contains(p) else { throw failure("Hover target is outside the active canvas viewport") }
                        let workbook = store.workbook
                        let revision = store.revision, selection = store.selection
                        let history = (store.canUndo, store.canRedo)
                        let motion = canvas.snapshotMotionState()
                        let damageBefore = canvas.snapshotHoverInvalidationState()
                        guard let event = NSEvent.mouseEvent(with: .mouseMoved,
                                                            location: canvas.convert(p, to: nil),
                                                            modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: window.windowNumber, context: nil,
                                                            eventNumber: 0, clickCount: 0, pressure: 0) else {
                            throw failure("Could not create native hover event")
                        }
                        canvas.mouseMoved(with: event)
                        // Observe this exact responder call before settling or refreshing.
                        // The metrics sum requested clipped rectangles, including overlaps.
                        let damageAfter = canvas.snapshotHoverInvalidationState()
                        for damage in [damageBefore, damageAfter] {
                            let keys = ["sequence", "fullView", "rectCount", "totalArea", "canvasArea"]
                            try check(keys.allSatisfy { damage[$0]?.isFinite == true }, "hover damage observation is incomplete or nonfinite")
                            let sequence = damage["sequence"] ?? .nan
                            let count = damage["rectCount"] ?? .nan
                            let area = damage["totalArea"] ?? .nan
                            let canvasArea = damage["canvasArea"] ?? .nan
                            try check(sequence >= 0 && sequence.rounded(.towardZero) == sequence, "invalid hover invalidation sequence")
                            try check(count >= 0 && count.rounded(.towardZero) == count, "invalid hover invalidation rectangle count")
                            try check(damage["fullView"] == 0 || damage["fullView"] == 1, "invalid hover full-view flag")
                            // Previous request metrics can outlive a viewport resize;
                            // canvasArea describes the current bounds, not that old batch.
                            try check(area >= 0 && canvasArea > 0, "invalid hover damage area")
                        }
                        if let expected = step["damage"] as? String {
                            if expected == "unchanged" {
                                try check(damageAfter == damageBefore, "same-target hover submitted another invalidation")
                            } else {
                                try check(damageAfter["sequence"] == (damageBefore["sequence"] ?? .nan) + 1,
                                          "changed hover must submit exactly one invalidation batch")
                                let fullView = damageAfter["fullView"] ?? .nan
                                let count = damageAfter["rectCount"] ?? .nan
                                let area = damageAfter["totalArea"] ?? .nan
                                let canvasArea = damageAfter["canvasArea"] ?? .nan
                                if expected == "localized" {
                                    try check(fullView == 0 && count > 0 && area > 0, "stationary hover did not submit localized dirty rectangles")
                                } else {
                                    try check(fullView == 1 && count == 1 && area == canvasArea, "interactive hover did not submit full-view fallback")
                                }
                                if let wanted = step["damageRectCount"] as? NSNumber {
                                    try check(count == wanted.doubleValue, "hover did not invalidate the expected old/new paint rectangles")
                                }
                            }
                        }
                        detail["damageBefore"] = damageBefore
                        detail["damageAfter"] = damageAfter
                        detail["damageAreaRatio"] = (damageAfter["totalArea"] ?? 0) / (damageAfter["canvasArea"] ?? 1)
                        detail["damageObservationScope"] = "Immediate native invalidation requests; overlapping areas are summed, not compositor damage or frame timing"
                        try check(store.workbook == workbook && store.revision == revision, "hover modified the document")
                        try check(store.selection == selection, "hover changed topic selection")
                        try check(store.canUndo == history.0 && store.canRedo == history.1, "hover changed undo history")
                        let afterMotion = canvas.snapshotMotionState()
                        for key in ["cameraTranslationX", "cameraTranslationY", "presentationScale"] {
                            try check(motion[key] == afterMotion[key], "hover moved the camera: " + key)
                        }
                        detail["point"] = ["x": p.x, "y": p.y]
                        detail["motionBefore"] = motion
                        detail["motionAfter"] = afterMotion
                        detail["kind"] = "Direct MapCanvas mouseMoved responder; no session-level pointer event"
                    case "click":
                        let count = step["count"] as? Int ?? 1
                        guard (1...2).contains(count), count == 1 || step["topic"] is String else {
                            throw failure("Double-click is limited to topic centers to prevent modal relationship editors")
                        }
                        let p = try point(step), flags = try modifiers(step)
                        try pointer(.leftMouseDown, at: p, modifiers: flags, clicks: count)
                        try pointer(.leftMouseUp, at: p, modifiers: flags, clicks: count)
                    case "key":
                        let key = try string(step, "key").lowercased(), flags = try modifiers(step)
                        let keys: [String: (UInt16, String)] = [
                            "tab": (48, "\t"), "return": (36, "\r"), "enter": (76, "\r"),
                            "space": (49, " "), "delete": (51, "\u{7f}"), "forward-delete": (117, "\u{f728}"),
                            "escape": (53, "\u{1b}"), "left": (123, "\u{f702}"), "right": (124, "\u{f703}"),
                            "down": (125, "\u{f701}"), "up": (126, "\u{f700}"), "f2": (120, "\u{f705}"),
                            "a": (0, "a"), "b": (11, "b"), "c": (8, "c"), "l": (37, "l"),
                            "z": (6, "z"), "v": (9, "v"), "]": (30, "]"), "0": (29, "0"),
                            "x": (7, "x"), "/": (44, "/"), "=": (24, "="), "+": (24, "+"), "-": (27, "-")]
                        guard let (code, characters) = keys[key] else { throw failure("Unsupported replay key: " + key) }
                        if flags.contains(.command), ["c", "x", "v"].contains(key), store.editingID != nil {
                            throw failure("Text-editor clipboard shortcuts are excluded; only isolated branch clipboard is supported")
                        }
                        if store.editingID == nil { window.makeFirstResponder(canvas) }
                        let phases: [NSEvent.EventType]
                        switch step["phase"] as? String {
                        case nil, "both": phases = [.keyDown, .keyUp]
                        case "down": phases = [.keyDown]
                        case "up": phases = [.keyUp]
                        default: throw failure("Unknown key phase")
                        }
                        for type in phases {
                            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                                              windowNumber: window.windowNumber, context: nil,
                                                              characters: characters, charactersIgnoringModifiers: characters,
                                                              isARepeat: false, keyCode: code) else {
                                throw failure("Could not create native key event")
                            }
                            if store.editingID != nil, let text = window.firstResponder as? NSTextView {
                                if type == .keyDown { text.keyDown(with: event) } else { text.keyUp(with: event) }
                            } else if type == .keyDown { canvas.keyDown(with: event) }
                            else { canvas.keyUp(with: event) }
                        }
                    case "type":
                        let text = try editor(), value = try string(step, "text")
                        let range = text.hasMarkedText() ? text.markedRange() : text.selectedRange()
                        text.insertText(value, replacementRange: range)
                    case "mark":
                        let text = try editor(), value = try string(step, "text")
                        let range = text.hasMarkedText() ? text.markedRange() : text.selectedRange()
                        text.setMarkedText(value, selectedRange: NSRange(location: (value as NSString).length, length: 0), replacementRange: range)
                    case "unmark": try editor().unmarkText()
                    case "drag", "drag-hold":
                        guard heldPointer == nil else { throw failure("Release the held pointer before beginning another drag") }
                        let id = try resolve(try string(step, "topic"))
                        guard let start = canvas.canvasPoint(for: id) else { throw failure("Drag source is not visible") }
                        let end: CGPoint
                        if let delta = step["delta"] as? [Double] {
                            guard delta.count == 2, delta.allSatisfy(\.isFinite) else { throw failure("Invalid drag delta") }
                            end = CGPoint(x: start.x + delta[0], y: start.y + delta[1])
                        } else if step["target"] as? String == "blank" {
                            let frames = Array(canvas.snapshotTopicFrames().values)
                            let candidates = [CGPoint(x: 0.95, y: 0.95), CGPoint(x: 0.05, y: 0.95), CGPoint(x: 0.95, y: 0.05), CGPoint(x: 0.05, y: 0.05)]
                                .map { CGPoint(x: canvas.bounds.width * $0.x, y: canvas.bounds.height * $0.y) }
                            guard let empty = candidates.first(where: { p in !frames.contains { $0.insetBy(dx: -40, dy: -40).contains(p) } }) else {
                                throw failure("No clear canvas corner for floating-topic drag")
                            }
                            end = empty
                        } else if let target = step["target"] as? String {
                            let targetID = try resolve(target)
                            guard let center = canvas.canvasPoint(for: targetID), let frame = canvas.snapshotTopicFrames()[targetID] else { throw failure("Drag target is not visible") }
                            let offset = step["targetOffset"] as? [Double] ?? [0, 0]
                            guard offset.count == 2, offset.allSatisfy(\.isFinite) else { throw failure("Invalid targetOffset") }
                            switch step["targetEdge"] as? String {
                            case "top": end = CGPoint(x: frame.midX, y: frame.minY + 1)
                            case "bottom": end = CGPoint(x: frame.midX, y: frame.maxY - 1)
                            case "left": end = CGPoint(x: frame.minX + 1, y: frame.midY)
                            case "right": end = CGPoint(x: frame.maxX - 1, y: frame.midY)
                            case nil: end = CGPoint(x: center.x + offset[0], y: center.y + offset[1])
                            default: throw failure("Unknown drag targetEdge")
                            }
                        } else { end = try point(step, topicKey: "destination", pointKey: "to") }
                        let flags = try modifiers(step)
                        try pointer(.leftMouseDown, at: start, modifiers: flags)
                        for i in 1...12 {
                            let t = CGFloat(i) / 12
                            try pointer(.leftMouseDragged, at: CGPoint(x: start.x + (end.x-start.x)*t, y: start.y + (end.y-start.y)*t), modifiers: flags)
                        }
                        if action == "drag-hold" { heldPointer = (end, flags) }
                        else { try pointer(.leftMouseUp, at: end, modifiers: flags) }
                    case "resize-image":
                        let id = try resolve(try string(step, "topic"))
                        guard let topic = store.sheet.find(id), let original = topic.imageDisplaySize,
                              let center = canvas.canvasPoint(for: id) else { throw failure("Resize source has no visible image") }
                        let originalParent = store.sheet.parent(of: id)
                        try pointer(.leftMouseDown, at: center)
                        try pointer(.leftMouseUp, at: center)
                        try settle()
                        guard let frame = canvas.snapshotImageFrames()[id] else { throw failure("Selected image has no snapshot geometry") }
                        let factor = try number(step, "factor", default: 1.5)
                        guard (0.1...4).contains(factor) else { throw failure("Image resize factor must be 0.1...4") }
                        let corner = step["corner"] as? String ?? "bottom-right"
                        let left: Bool, top: Bool
                        switch corner {
                        case "top-left": left = true; top = true
                        case "top-right": left = false; top = true
                        case "bottom-left": left = true; top = false
                        case "bottom-right": left = false; top = false
                        default: throw failure("Unknown image corner")
                        }
                        let start = CGPoint(x: left ? frame.minX : frame.maxX, y: top ? frame.minY : frame.maxY)
                        let end = CGPoint(x: start.x + frame.width * (factor - 1) * (left ? -1 : 1),
                                          y: start.y + frame.height * (factor - 1) * (top ? -1 : 1))
                        let revision = store.revision
                        try pointer(.leftMouseDown, at: start)
                        for i in 1...12 {
                            let t = CGFloat(i) / 12
                            try pointer(.leftMouseDragged, at: CGPoint(x: start.x + (end.x-start.x)*t, y: start.y + (end.y-start.y)*t))
                        }
                        let cancelled = step["cancel"] as? Bool ?? false
                        if cancelled {
                            for type: NSEvent.EventType in [.keyDown, .keyUp] {
                                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                                  context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                                  isARepeat: false, keyCode: 53) else { throw failure("Could not create resize-cancel key event") }
                                if type == .keyDown { canvas.keyDown(with: event) } else { canvas.keyUp(with: event) }
                            }
                        }
                        try pointer(.leftMouseUp, at: end)
                        guard let resized = store.sheet.find(id)?.imageDisplaySize else { throw failure("Resized image disappeared") }
                        try check(store.sheet.parent(of: id) == originalParent, "image resize accidentally reparented its topic")
                        try check(store.revision - revision == (cancelled ? 0 : 1), "image resize must commit exactly one transaction, or none when cancelled")
                        if cancelled { try check(resized == original, "Escape did not discard image resize preview") }
                        detail["beforeImageSize"] = [original.width, original.height]
                        detail["afterImageSize"] = [resized.width, resized.height]
                        detail["factor"] = factor; detail["cancelled"] = cancelled
                        detail["revisionDelta"] = store.revision - revision
                    case "magnify", "scroll":
                        let p = try point(step), flags = try modifiers(step)
                        let event = SnapshotGestureEvent(kind: action == "magnify" ? .magnify : .scrollWheel,
                                                         point: canvas.convert(p, to: nil), flags: flags,
                                                         magnification: try number(step, "amount", default: 0),
                                                         dx: try number(step, "dx", default: 0), dy: try number(step, "dy", default: 0),
                                                         precise: step["precise"] as? Bool ?? true)
                        if action == "magnify" { canvas.magnify(with: event) } else { canvas.scrollWheel(with: event) }
                        if action == "magnify", let ref = step["topic"] as? String,
                           step["assertAnchor"] as? Bool ?? true {
                            let id = try resolve(ref)
                            guard let after = canvas.canvasPoint(for: id) else { throw failure("Zoom anchor topic disappeared") }
                            let drift = hypot(after.x - p.x, after.y - p.y)
                            detail["anchorDriftPoints"] = drift
                            try check(drift < 0.01, "pointer-centered zoom drifted by \(drift) points")
                        }
                    case "undo-editor-before-refresh":
                        let completion = try string(step, "completion")
                        let text = try editor()
                        guard let id = store.editingID, let originalTitle = store.sheet.find(id)?.title,
                              text.string != originalTitle, !text.hasMarkedText(), store.canUndo else {
                            throw failure("Revoked-editor race requires a changed unmarked native draft and an unrelated undoable mutation")
                        }
                        let event: NSEvent?
                        if completion == "tab" {
                            event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     characters: "\t", charactersIgnoringModifiers: "\t",
                                                     isARepeat: false, keyCode: 48)
                            guard event != nil else { throw failure("Could not create revoked-editor native Tab event") }
                        } else { event = nil }
                        let revision = store.revision
                        // Deliberately atomic: no RunLoop turn, await, explicit
                        // canvas refresh, or replay settle is allowed between
                        // programmatic undo and delivery to this captured editor.
                        store.undo()
                        let afterUndoBook = store.workbook
                        let afterUndoRevision = store.revision
                        let afterUndoSelection = store.selection
                        let afterUndoSheet = store.sheetIndex
                        let afterUndoHistory = (store.canUndo, store.canRedo)
                        let afterUndoState = state()
                        try check(afterUndoRevision == revision + 1 && store.editingID == nil && store.canRedo,
                                  "programmatic undo did not revoke the editing request with redo available")
                        try check(store.sheet.find(id)?.title == originalTitle,
                                  "race fixture undo changed the title instead of an unrelated field")
                        try check(window.firstResponder === text && text.isDescendant(of: canvas),
                                  "race precondition failed: native editor refreshed before completion delivery")
                        if let event { text.keyDown(with: event) }
                        else { try check(window.makeFirstResponder(nil), "native focus-loss completion was refused") }
                        try check(store.workbook == afterUndoBook, "revoked editor completion changed the restored workbook")
                        try check(store.revision == afterUndoRevision, "revoked editor completion created an extra transaction")
                        try check(store.canUndo == afterUndoHistory.0 && store.canRedo == afterUndoHistory.1,
                                  "revoked editor completion damaged undo/redo history")
                        try check(store.selection == afterUndoSelection && store.sheetIndex == afterUndoSheet,
                                  "revoked editor completion changed restored selection or sheet")
                        try check(store.editingID == nil, "revoked Tab started a new editing request")
                        try check(store.sheet.find(id)?.title == originalTitle, "revoked editor committed its stale title")
                        detail["completion"] = completion
                        detail["postUndoState"] = afterUndoState
                        detail["postCompletionState"] = state()
                        detail["workbookPreserved"] = true; detail["historyPreserved"] = true
                        detail["staleTitleDiscarded"] = true; detail["nativeEditorPresentAfterUndo"] = true
                        detail["revisionDelta"] = store.revision - revision
                        detail["kind"] = "Atomic programmatic Store undo followed by actual native completion before queued refresh; not menu Undo dispatch"
                    case "commit-input":
                        let expected = try string(step, "result")
                        let revision = store.revision
                        if expected == "composition-refused" {
                            let text = try editor()
                            guard text.hasMarkedText() else { throw failure("Composition refusal requires an active marked native editor") }
                            let workbook = store.workbook
                            let editingID = store.editingID
                            let selection = store.selection
                            let undo = store.canUndo, redo = store.canRedo
                            let draft = NSAttributedString(attributedString: text.attributedString())
                            let markedRange = text.markedRange(), selectedRange = text.selectedRange()
                            var refusal: Error?
                            do { try WorkspaceInputCommit.commit(in: window, store: store) }
                            catch { refusal = error }
                            guard let refusal else { throw failure("Shared input commit accepted unfinished marked text") }
                            try check(WorkspaceInputCommit.isCompositionInProgress(refusal), "shared commit returned the wrong composition error")
                            // Give the same existing callbacks a turn before testing that
                            // refusal preserved both the model and the native draft.
                            try settle()
                            try check(store.workbook == workbook && store.revision == revision, "composition refusal modified the workbook or revision")
                            try check(store.editingID == editingID && store.selection == selection, "composition refusal changed editing or selection")
                            try check(store.canUndo == undo && store.canRedo == redo, "composition refusal changed history availability")
                            try check(window.firstResponder === text, "composition refusal stole native editor focus")
                            try check(text.attributedString().isEqual(to: draft), "composition refusal changed the native draft")
                            try check(text.hasMarkedText() && text.markedRange() == markedRange && text.selectedRange() == selectedRange,
                                      "composition refusal changed marked text or the insertion range")
                            let value = refusal as NSError
                            detail["errorDomain"] = value.domain; detail["errorCode"] = value.code
                            detail["modelUnchanged"] = true; detail["draftUnchanged"] = true
                            detail["focusUnchanged"] = true; detail["markedRangeUnchanged"] = true
                        } else {
                            try WorkspaceInputCommit.commit(in: window, store: store)
                            try check(store.editingID == nil, "shared input commit left a pending topic draft")
                        }
                        detail["result"] = expected
                        detail["revisionDelta"] = store.revision - revision
                        detail["kind"] = "shared save/replacement input boundary in hidden host; native marked-text protocol, not OS IME certification"
                    case "save-workbook":
                        let path = try string(step, "path")
                        let destination = URL(fileURLWithPath: path).standardizedFileURL
                        guard !FileManager.default.fileExists(atPath: destination.path) else { throw failure("Snapshot artifact destination already exists") }
                        try MindMapArchive.save(store.workbookForSaving, to: destination)
                        detail["artifactPath"] = destination.path
                        detail["kind"] = "artifact capture of current store; not native input coverage"
                    case "assert": try assertions(step, allowStepMetadata: true)
                    case "remember": break
                    default: throw failure("Unknown snapshot action: " + action)
                    }
                    // Hover owns its precise invalidation requests. Do not
                    // replace them with a QA-induced full canvas refresh.
                    try settle(refreshCanvas: action != "hover")
                    if let name = step["remember"] as? String {
                        guard !name.isEmpty else { throw failure("Empty remembered reference name") }
                        references[name] = try resolve(step["topic"] as? String ?? "selected")
                    }
                    if let name = step["rememberPoint"] as? String {
                        let id = try resolve(step["topic"] as? String ?? "selected")
                        guard let point = canvas.canvasPoint(for: id) else { throw failure("Cannot remember hidden topic point") }
                        rememberedPoints[name] = point
                    }
                    if let expected = step["expect"] as? [String: Any] { try assertions(expected) }
                    if let delta = step["expectRevisionDelta"] as? Int {
                        try check(store.revision - (before["revision"] as? Int ?? store.revision) == delta, "revision delta did not match")
                    }
                    reports.append(["index": index + 1, "action": action, "passed": true,
                                    "before": before, "after": state(), "detail": detail])
                } catch {
                    throw failure("Action step \(index + 1): \(error.localizedDescription)")
                }
            }
        }
        guard heldPointer == nil else { throw failure("Action replay ended with an unreleased held drag") }
        return ["passed": true, "stepCount": reports.count, "assertionCount": assertionCount,
                "steps": reports, "references": references.mapValues(\.uuidString),
                "clipboard": "isolated named pasteboard; general pasteboard untouched",
                "scope": "Direct native AppKit responder events in hidden prohibited window; no hardware/OS IME or menu-bar claim"]
    }
}

/// NSEvent's generic factory cannot construct trackpad magnification events.
/// This payload overrides only the properties consumed by MapCanvas's native
/// magnify/scroll handlers; it is never posted to an event queue.
private final class SnapshotGestureEvent: NSEvent {
    private let eventKind: NSEvent.EventType
    private let eventPoint: CGPoint
    private let eventFlags: NSEvent.ModifierFlags
    private let amount: CGFloat
    private let horizontal: CGFloat
    private let vertical: CGFloat
    private let precise: Bool
    init(kind: NSEvent.EventType, point: CGPoint, flags: NSEvent.ModifierFlags,
         magnification: Double, dx: Double, dy: Double, precise: Bool) {
        eventKind = kind; eventPoint = point; eventFlags = flags
        amount = CGFloat(magnification); horizontal = CGFloat(dx); vertical = CGFloat(dy); self.precise = precise
        super.init()
    }
    required init?(coder: NSCoder) { return nil }
    override var type: NSEvent.EventType { eventKind }
    override var locationInWindow: NSPoint { eventPoint }
    override var modifierFlags: NSEvent.ModifierFlags { eventFlags }
    override var magnification: CGFloat { amount }
    override var scrollingDeltaX: CGFloat { horizontal }
    override var scrollingDeltaY: CGFloat { vertical }
    override var hasPreciseScrollingDeltas: Bool { precise }
}
