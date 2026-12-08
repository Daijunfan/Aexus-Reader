import AppKit
import SwiftUI
import Darwin
import CoreFoundation
import MindMapCore
import MindMapCodec
import MindMapCanvas
import MindMapUI

/// Explicit diagnostic policy for native motion-tick frame work only.
/// The SDK makes NSThread.qualityOfService read-only after a thread starts;
/// use the documented current-pthread request and restore its exact old value.
@MainActor enum UISnapshotRenderQoS: String {
    case inherited, interactive

    static let scope = "native motion-tick update and optional first draw"
    static let observationKind = "observed requested pthread QoS; excludes effective overrides and hardware scheduling"

    private struct Observation {
        let qosClass: qos_class_t
        let relativePriority: Int32
        let getResultCode: Int32

        var json: [String: Any] {
            ["classRawValue": qosClass.rawValue, "relativePriority": relativePriority,
             "getResultCode": getResultCode]
        }
        func matches(_ other: Observation) -> Bool {
            qosClass == other.qosClass && relativePriority == other.relativePriority
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "AexusMind.UISnapshotRenderQoS", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// The closure owns the existing timers. All policy operations and
    /// observations here occur before or after that unchanged timed work.
    func withFrameWork(_ work: () throws -> Void) throws -> [String: Any] {
        guard Thread.isMainThread else { throw Self.failure("Render QoS frame work requires the current main thread") }
        let thread = pthread_self()
        func read(_ phase: String) throws -> Observation {
            guard pthread_equal(thread, pthread_self()) != 0 else {
                throw Self.failure("Render QoS scope changed pthread during " + phase)
            }
            var qosClass = QOS_CLASS_UNSPECIFIED
            var relativePriority: Int32 = 0
            let result = pthread_get_qos_class_np(thread, &qosClass, &relativePriority)
            guard result == 0 else {
                throw Self.failure("pthread_get_qos_class_np failed during \(phase), code \(result)")
            }
            return Observation(qosClass: qosClass, relativePriority: relativePriority, getResultCode: result)
        }
        let before = try read("entry")
        if self == .interactive {
            guard [QOS_CLASS_USER_INTERACTIVE, QOS_CLASS_USER_INITIATED, QOS_CLASS_DEFAULT,
                   QOS_CLASS_UTILITY, QOS_CLASS_BACKGROUND].contains(before.qosClass),
                  (Int32(QOS_MIN_RELATIVE_PRIORITY)...0).contains(before.relativePriority) else {
                throw Self.failure("Interactive render QoS requires a restorable named inherited class and relative priority; unspecified is unsupported")
            }
        }

        var restorationPending = false
        var requestResultCode: Int32?
        var restoreResultCode: Int32?
        func restoreVerified() throws -> Observation {
            guard pthread_equal(thread, pthread_self()) != 0 else {
                throw Self.failure("Cannot restore render QoS on a different pthread")
            }
            let result = pthread_set_qos_class_self_np(before.qosClass, before.relativePriority)
            restoreResultCode = result
            guard result == 0 else {
                throw Self.failure("pthread QoS restoration failed, code \(result)")
            }
            let restored = try read("restoration")
            guard restored.matches(before) else {
                throw Self.failure("pthread QoS restoration did not recover the exact inherited class and relative priority")
            }
            restorationPending = false
            return restored
        }
        // Established before the first setter. Explicit restoration below is
        // checked on success and error paths; this is a final cleanup fallback.
        defer {
            if restorationPending {
                do { _ = try restoreVerified() }
                catch {
                    FileHandle.standardError.write(Data(("ui-snapshot QoS cleanup failed: " + error.localizedDescription + "\n").utf8))
                }
            }
        }
        do {
            let observedAtEntry: Observation
            if self == .interactive {
                restorationPending = true
                let result = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
                requestResultCode = result
                guard result == 0 else {
                    throw Self.failure("Interactive pthread QoS request failed, code \(result)")
                }
                observedAtEntry = try read("interactive request")
                guard observedAtEntry.qosClass == QOS_CLASS_USER_INTERACTIVE,
                      observedAtEntry.relativePriority == 0 else {
                    throw Self.failure("Interactive pthread QoS request was not observed before frame work")
                }
            } else {
                observedAtEntry = before
            }
            try work()
            let observedAfterWork = try read("after frame work")
            if self == .interactive {
                guard observedAfterWork.qosClass == QOS_CLASS_USER_INTERACTIVE,
                      observedAfterWork.relativePriority == 0 else {
                    throw Self.failure("Requested pthread QoS changed during interactive frame work")
                }
            }
            let afterScope: Observation
            if self == .interactive {
                afterScope = try restoreVerified()
            } else {
                afterScope = observedAfterWork
            }
            return [
                "requestedMode": rawValue, "scope": Self.scope, "observationKind": Self.observationKind,
                "setupAndRestorationOutsideTimers": true, "setterCalled": self == .interactive,
                "requestResultCode": requestResultCode.map { $0 as Any } ?? NSNull(),
                "restoreResultCode": restoreResultCode.map { $0 as Any } ?? NSNull(),
                "restorationRequired": self == .interactive, "restorationVerified": self == .interactive,
                "before": before.json, "observedAtEntry": observedAtEntry.json,
                "observedAfterWork": observedAfterWork.json, "afterScope": afterScope.json
            ]
        } catch {
            let frameError = error
            if restorationPending {
                do { _ = try restoreVerified() }
                catch {
                    throw Self.failure("Frame failed: \(frameError.localizedDescription); restoration failed: \(error.localizedDescription)")
                }
            }
            throw frameError
        }
    }
}

/// Real workspace rendering and responder replay. The window is never ordered.
@MainActor enum UISnapshot {
    private static func error(_ message: String) -> NSError {
        NSError(domain: "AexusMind.UISnapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func rect(_ r: CGRect) -> [String: Double] {
        ["x": r.minX, "y": r.minY, "width": r.width, "height": r.height]
    }
    private static func milliseconds(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
    private static func statistics(_ values: [Double]) -> [String: Double] {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return [:] }
        return ["p50Milliseconds": sorted[(sorted.count-1)/2],
                "p95Milliseconds": sorted[Int(Double(sorted.count-1)*0.95)],
                "maxMilliseconds": sorted.last!, "minMilliseconds": sorted.first!]
    }
    private static func findCanvas(_ view: NSView) -> MapCanvas? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let canvas = view as? MapCanvas {
            guard canvas.window != nil, let store = canvas.store,
                  store.workspaceMode == canvas.workspaceRole.rawValue else { return nil }
            return canvas
        }
        for child in view.subviews { if let canvas = findCanvas(child) { return canvas } }
        return nil
    }
    static func run(_ arguments: [String]) throws {
        let setupStart = ContinuousClock.now
        var flags: [String:String] = [:]
        var input: String?
        var json = false
        var i = 0
        while i < arguments.count {
            let a = arguments[i]; i += 1
            if a == "--json" || a == "-j" || a == "--json=true" { json = true; continue }
            if a == "--json=false" { json = false; continue }
            if a == "--minimap" { flags["minimap"] = "true"; continue }
            if a == "--native-chrome" || a == "--native-chrome=true" { flags["native-chrome"] = "true"; continue }
            if a == "--native-chrome=false" { flags["native-chrome"] = "false"; continue }
            if a == "--help" || a == "-h" {
                let usage = """
                Usage: aexus-mind ui-snapshot [file] --scene home|documents|gallery|welcome|map|style|skeleton|theme|insert|marker|outline|pitch|pitch-notes|zen|search|mixed|tasks|notes|image|equation|links|task-details --appearance light|dark --output file.png [--geometry file.json] [--width 1440 --height 900 --scale 2] [--json]
                  --select REF         Select root, unique title, UUID or foreign topic ID
                  --focus REF          Fit a selected branch
                  --zoom FACTOR        Set camera scale after fitting (0.002...4)
                  --minimap            Show the real canvas minimap
                  --actions-file PATH  Replay native responder events and assert state, offscreen
                    Motion replay: motion-begin, native events, motion-sample {time,path,scale}, motion-end.
                    motion-tick samples scene-update CPU cost without raster; drag-hold / pointer-up capture drag previews.
                    motion-change exercises production store options and is not physical button coverage.
                  --render-qos MODE    inherited (default) or interactive; native --actions-file motion-tick only
                    Interactive requests the current main pthread class for update + optional first draw,
                    restores its exact prior class/relative priority per tick, and excludes setup, PNG and I/O.
                    Class setup/restoration are outside existing timers; this does not measure display FPS.
                  --workspace-actions-file PATH  Replay shared workspace actions in the hidden host
                  --document-actions-file PATH   Replay the production Home/document shell (all editor scenes)
                  --pitch-motion-file PATH       Sample the production Pitch camera/spotlight using explicit times (pitch scene)
                  --native-chrome      Real titled chrome is mandatory and default; also writes OUTPUT.chrome.png
                  --benchmark-frames N Measure complete host CPU raster captures (1...240)
                  --benchmark-render N Measure actual canvas draw path (1...240)
                  --benchmark-layout N Measure full layout and structural geometry (1...240)
                  --idle-seconds N     Observe hidden-window run-loop CPU time (0...10)
                These CPU observations are not a hardware display refresh-rate measurement.
                """
                if CLI.requestsJSON(arguments) {
                    let data = try JSONSerialization.data(withJSONObject: [
                        "ok": true, "command": "ui-snapshot", "usage": usage,
                        "renderQoSModes": ["inherited", "interactive"], "defaultRenderQoS": "inherited",
                        "renderQoSScope": UISnapshotRenderQoS.scope,
                        "scenes": ["home","documents","gallery","welcome","map","style","skeleton","theme","insert","marker",
                                   "outline","code","code-mermaid","pitch","pitch-notes","zen","search","mixed","tasks","notes","details","image",
                                   "media","equation","links","task","task-details"]
                    ], options: [.sortedKeys])
                    print(String(decoding: data, as: UTF8.self))
                } else { print(usage) }
                return
            }
            if a.hasPrefix("--") {
                let parts = a.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                let rawKey = String(parts[0].dropFirst(2))
                let key = rawKey == "view" ? "scene" : rawKey
                guard ["scene","appearance","output","geometry","width","height","scale","sheet","template",
                       "benchmark-frames","benchmark-render","benchmark-layout","actions-file","workspace-actions-file","document-actions-file","pitch-motion-file",
                       "select","focus","zoom","idle-seconds","native-chrome","render-qos"].contains(key) else { throw error("Unknown flag: "+a) }
                if parts.count == 2 { flags[key] = parts[1] }
                else {
                    guard i < arguments.count, !arguments[i].hasPrefix("--") else { throw error("Missing value: "+a) }
                    flags[key] = arguments[i]; i += 1
                }
            } else {
                guard input == nil else { throw error("Only one input workbook is allowed") }
                input = a
            }
        }
        guard let renderQoS = UISnapshotRenderQoS(rawValue: flags["render-qos"] ?? "inherited") else {
            throw error("--render-qos must be inherited or interactive")
        }
        guard renderQoS != .interactive || flags["actions-file"] != nil else {
            throw error("--render-qos interactive requires --actions-file and applies only to native motion-tick frame work")
        }
        let scene = flags["scene"] ?? "map"
        guard ["home","documents","gallery","map","style","skeleton","insert","marker","outline","code","code-mermaid","pitch","pitch-notes","zen","search","mixed","tasks","welcome","theme","notes","details","image","media","equation","links","task","task-details"].contains(scene) else { throw error("Unknown scene: "+scene) }
        let usesDocumentShell = scene != "gallery"
        if flags["pitch-motion-file"] != nil {
            guard scene == "pitch", flags["actions-file"] == nil,
                  flags["workspace-actions-file"] == nil, flags["document-actions-file"] == nil else {
                throw error("--pitch-motion-file requires the standalone pitch scene and cannot combine replay files")
            }
        }
        if let value = flags["native-chrome"], !["true", "false"].contains(value) {
            throw error("--native-chrome must be true or false")
        }
        guard flags["native-chrome"] != "false" else {
            throw error("Borderless snapshots are no longer supported; native titled chrome is required for reliable UI validation")
        }
        let nativeChrome = true
        if flags["document-actions-file"] != nil {
            guard usesDocumentShell else { throw error("--document-actions-file requires a document workspace scene") }
            guard flags["actions-file"] == nil, flags["workspace-actions-file"] == nil else {
                throw error("Use nested native/workspace steps in --document-actions-file instead of combining action files")
            }
        }
        let appearance = flags["appearance"] ?? "light"
        guard ["light","dark"].contains(appearance) else { throw error("Appearance must be light or dark") }
        guard let output = flags["output"], !output.isEmpty else { throw error("--output is required") }
        let geometry = flags["geometry"] ?? URL(fileURLWithPath: output).deletingPathExtension().appendingPathExtension("json").path
        guard URL(fileURLWithPath:output).standardizedFileURL != URL(fileURLWithPath:geometry).standardizedFileURL else { throw error("PNG and geometry paths must differ") }
        guard let width = Int(flags["width"] ?? "1440"), let height = Int(flags["height"] ?? "900"),
              let scale = Int(flags["scale"] ?? "2"), (1010...4096).contains(width),
              ((usesDocumentShell ? 604 : 560)...2160).contains(height),
              (1...3).contains(scale), width * height * scale * scale <= 60_000_000 else { throw error("Invalid viewport or pixel budget") }
        func count(_ key: String) throws -> Int {
            guard let raw = flags[key] else { return 0 }
            guard let number = Int(raw), (1...240).contains(number) else { throw error(key+" must be 1...240") }
            return number
        }
        let captureCount = try count("benchmark-frames")
        let renderCount = try count("benchmark-render")
        let layoutCount = try count("benchmark-layout")
        guard let idleSeconds = Double(flags["idle-seconds"] ?? "0"), idleSeconds.isFinite,
              (0...10).contains(idleSeconds) else { throw error("idle-seconds must be 0...10") }
        var requestedZoom: Double?
        if let value = flags["zoom"] {
            guard let zoom = Double(value), zoom.isFinite, (0.002...4).contains(zoom) else { throw error("zoom must be 0.002...4") }
            requestedZoom = zoom
        }
        let book: Workbook
        if let input { book = try MindMapArchive.load(URL(fileURLWithPath: input)) }
        else if let template = flags["template"] {
            guard let descriptor = TemplateLibrary.lookup(template) else { throw error("Unknown template: "+template) }
            book = descriptor.makeWorkbook()
        } else if scene == "mixed" {
            book = TemplateLibrary.lookup("mixed-launch-plan")?.makeWorkbook() ?? Workbook.structureShowcase()
        } else {
            var example = Workbook.sample()
            example.sheets[0].theme = appearance == "dark" ? "midnight" : "frost"
            // The notes scene must exercise the actual panel, whose production
            // behavior intentionally hides it for an empty topic. Explicit input
            // workbooks and templates are never rewritten by this fixture.
            if scene == "pitch-notes" {
                example.sheets[0].root.notes = """
                # Presenter notes
                A clear opening gives the audience a useful overview.

                - Capture the main idea before exploring details.
                - Explain the connection between **Ideas**, **Plan**, and **Create**.
                - Pause for questions, then return to the map.

                ## Next steps
                Review the milestones, assign owners, and record the decision.
                These notes remain local to this topic and travel with the workbook.
                """
            }
            example.sheets.append(Sheet(title:"Sheet 2"))
            book = example
        }
        guard !book.sheets.isEmpty else { throw error("Workbook is empty") }
        let app = NSApplication.shared
        let initialActivationPolicy = app.activationPolicy()
        // The embedded CLI metadata must take precedence over the enclosing GUI
        // bundle before AppKit connects to the window server. A later policy reset
        // would hide an incorrectly packaged helper and is intentionally rejected.
        guard Bundle.main.bundleIdentifier == "com.aexus.mindmap.cli",
              Bundle.main.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool == true,
              initialActivationPolicy == .prohibited else {
            throw error("The CLI requires its embedded background-only application identity")
        }
        _ = app.setActivationPolicy(.prohibited)
        guard app.activationPolicy() == .prohibited else { throw error("Could not prohibit application activation") }
        let store = MindStore(workbook: book)
        if let sheet = flags["sheet"] {
            guard let index = Int(sheet), (1...book.sheets.count).contains(index) else { throw error("Invalid sheet index") }
            store.switchSheet(index-1)
        }
        func resolve(_ reference: String) throws -> UUID {
            if reference == "root" { return store.sheet.root.id }
            let candidates = store.sheet.allTopics.filter {
                $0.id.uuidString.caseInsensitiveCompare(reference) == .orderedSame ||
                $0.foreignID == reference || $0.title == reference
            }
            guard candidates.count == 1 else { throw error("Topic is missing or ambiguous: "+reference) }
            return candidates[0].id
        }
        if scene == "map" || scene == "mixed" { store.selection = [] }
        if scene == "search" { store.query = store.sheet.root.title }
        if let selection = flags["select"] { store.selection = [try resolve(selection)] }
        if let focus = flags["focus"] { store.focusID = try resolve(focus) }
        store.showMinimap = flags["minimap"] == "true"
        let documents: WorkspaceDocuments?
        let view: AnyView
        if usesDocumentShell {
            if let input { store.markSaved(url: URL(fileURLWithPath: input).standardizedFileURL) }
            let initialStore: MindStore? = scene != "home" || input != nil || flags["template"] != nil ? store : nil
            let session = WorkspaceDocuments(initialStore: initialStore, startsAtHome: scene == "home")
            documents = session
            let editorScene = ["map", "mixed"].contains(scene) ? "inspector-map" : (["home", "documents"].contains(scene) ? "map" : scene)
            view = AnyView(DocumentWorkspace(documents: session, snapshotScene: editorScene))
        } else {
            documents = nil
            if scene == "gallery" { view = AnyView(TemplateGallery(onSelect: {_ in}, onBlank: {}, onClose: {})) }
            else { view = AnyView(WorkspaceView(store:store,snapshotScene:scene == "map" || scene == "mixed" ? "inspector-map" : scene)) }
        }
        func currentStore() -> MindStore? {
            if let documents { return documents.activeStore }
            return store
        }
        let size = CGSize(width:width,height:height)
        let recorder = SnapshotGeometryRecorder()
        let pitchMotion = flags["pitch-motion-file"].map { _ in PitchMotionCapture() }
        defer { pitchMotion?.end() }
        let host = NSHostingView(rootView:view.environment(\.colorScheme, appearance == "dark" ? .dark : .light)
            .environment(\.mindMapLocalizedChinese, MindMapTheme.systemPrefersChinese)
            .environment(\.snapshotGeometryRecorder,recorder).environment(\.pitchMotionCapture,pitchMotion))
        if nativeChrome {
            // This offscreen host owns an explicit full-content viewport. Do not
            // publish SwiftUI min/ideal/max sizes back to the titled NSWindow:
            // its titlebar-excluded content minimum otherwise prevents resizing
            // the full-size host down to the requested 604-point shell height.
            host.sizingOptions = []
        }
        host.frame = CGRect(origin:.zero,size:size)
        host.appearance = NSAppearance(named:appearance == "dark" ? .darkAqua : .aqua)
        // Every snapshot uses the production native titlebar and standard controls.
        // Full-frame hit testing must see the same interception layers as the app.
        let windowStyle = WorkspaceWindowConfiguration.styleMask
        let window = NSWindow(contentRect:CGRect(x:-20000,y:-20000,width:width,height:height), styleMask:windowStyle, backing:.buffered, defer:true)
        window.isReleasedWhenClosed = false
        window.appearance = host.appearance
        window.contentView = host
        WorkspaceWindowConfiguration.configure(window)
        // Never orderFront, makeKey, activate, or post session-level events.
        defer { window.contentView = nil; window.close() }
        func settle() {
            for _ in 0..<8 {
                host.layoutSubtreeIfNeeded()
                _ = RunLoop.current.run(mode:.default,before:Date(timeIntervalSinceNow:0.015))
            }
        }
        func requireNativeViewport(_ phase: String) throws {
            guard nativeChrome else { return }
            guard abs(host.bounds.width - size.width) < 0.01,
                  abs(host.bounds.height - size.height) < 0.01 else {
                throw error("Native chrome did not preserve the requested logical content viewport during \(phase): requested \(size), actual \(host.bounds.size), window \(window.frame.size), content minimum \(window.contentMinSize)")
            }
        }
        settle(); settle()
        if nativeChrome {
            // Preserve the requested logical content viewport using actual native
            // layout, without assuming a fixed system titlebar height.
            for _ in 0..<3 {
                let dw = size.width - host.bounds.width, dh = size.height - host.bounds.height
                if abs(dw) < 0.01 && abs(dh) < 0.01 { break }
                var frame = window.frame
                frame.size.width += dw; frame.size.height += dh
                window.setFrame(frame, display: false)
                settle()
            }
            try requireNativeViewport("initial layout")
        }
        if let requestedZoom {
            guard let activeStore = currentStore() else { throw error("Zoom requires an active document") }
            activeStore.zoom = requestedZoom; findCanvas(host)?.refresh(); settle()
        }
        var pitchMotionReport: [String: Any]?
        if let path = flags["pitch-motion-file"], let pitchMotion {
            pitchMotionReport = try UISnapshotPitchMotion.run(path: path, host: host, window: window,
                store: store, capture: pitchMotion, recorder: recorder, settle: settle, resolve: resolve)
            settle()
        }
        var actionReport: [String:Any]?
        if let path = flags["actions-file"] {
            guard let activeStore = currentStore() else { throw error("Native actions require an active document") }
            actionReport = try UISnapshotActions.run(path:path,host:host,store:activeStore,renderQoS:renderQoS)
            settle()
        }
        var workspaceActionReport: [String:Any]?
        if let path = flags["workspace-actions-file"] {
            guard let activeStore = currentStore() else { throw error("Workspace actions require an active document") }
            workspaceActionReport = try UISnapshotWorkspaceActions.run(path:path,host:host,store:activeStore,recorder:recorder)
            settle()
        }
        var documentActionReport: [String:Any]?
        if let path = flags["document-actions-file"] {
            guard let documents else { throw error("Document actions require the production document shell") }
            documentActionReport = try UISnapshotDocumentActions.run(path:path,host:host,documents:documents,recorder:recorder)
            settle()
        }
        guard !window.isVisible, app.activationPolicy() == .prohibited,
              app.windows.allSatisfy({ !$0.isVisible }),
              window.attachedSheet == nil, app.modalWindow == nil else { throw error("Offscreen invariant violated") }
        host.displayIfNeeded()
        try requireNativeViewport("capture after replay")
        let setupMilliseconds = milliseconds(setupStart.duration(to:.now))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width*scale,pixelsHigh:height*scale,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else { throw error("Could not allocate bitmap") }
        bitmap.size = size
        let start = ContinuousClock.now
        host.cacheDisplay(in:host.bounds,to:bitmap)
        var benchmark: [String:Any] = [
            "firstCaptureMilliseconds":milliseconds(start.duration(to:.now)),
            "setupMilliseconds":setupMilliseconds,
            "kind":"offscreen CPU raster capture, not display refresh FPS"
        ]
        if captureCount > 0 {
            var samples: [Double] = []
            for _ in 0..<captureCount {
                let t = ContinuousClock.now
                host.cacheDisplay(in:host.bounds,to:bitmap)
                samples.append(milliseconds(t.duration(to:.now)))
            }
            benchmark["frames"] = captureCount
            for (key,value) in statistics(samples) { benchmark[key] = value }
        }
        if renderCount > 0 {
            guard let canvas = findCanvas(host) else { throw error("This scene has no native canvas to benchmark") }
            benchmark["canvasRender"] = canvas.snapshotRenderBenchmark(frames:renderCount,scale:scale)
            benchmark["canvasRenderKind"] = "actual canvas CPU drawing into a Retina bitmap; excludes window compositor"
        }
        if layoutCount > 0 {
            guard let benchmarkStore = currentStore() else { throw error("Layout benchmark requires an active document") }
            var layouts: [Double] = [], structures: [Double] = []
            var frames = 0, connections = 0
            _ = MindLayout.compute(benchmarkStore.sheet)
            for _ in 0..<layoutCount {
                let t = ContinuousClock.now
                let result = MindLayout.compute(benchmarkStore.sheet)
                let t1 = ContinuousClock.now
                let structural = StructureGeometry.compute(benchmarkStore.sheet,layout:result)
                let t2 = ContinuousClock.now
                frames = result.frames.count; connections = structural.connections.count
                layouts.append(milliseconds(t.duration(to:t1)))
                structures.append(milliseconds(t1.duration(to:t2)))
            }
            benchmark["layout"] = statistics(layouts)
            benchmark["structureGeometry"] = statistics(structures)
            benchmark["layoutSamples"] = layoutCount
            benchmark["layoutTopicFrames"] = frames
            benchmark["layoutConnections"] = connections
        }
        if idleSeconds > 0 {
            let cpuStart = clock()
            let wallStart = ProcessInfo.processInfo.systemUptime
            let end = Date(timeIntervalSinceNow:idleSeconds)
            while Date() < end {
                let next = min(end,Date(timeIntervalSinceNow:0.05))
                if !RunLoop.current.run(mode:.default,before:next) {
                    Thread.sleep(forTimeInterval:max(0,min(0.01,end.timeIntervalSinceNow)))
                }
            }
            let wall = ProcessInfo.processInfo.systemUptime-wallStart
            let cpu = Double(clock()-cpuStart)/Double(CLOCKS_PER_SEC)
            benchmark["idle"] = ["wallSeconds":wall,"cpuSeconds":cpu,"cpuPercentOfOneCore":100*cpu/max(wall,0.0001)]
            benchmark["idleKind"] = "hidden snapshot window run loop; not a visible editor energy certification"
        }
        guard !window.isVisible, app.activationPolicy() == .prohibited,
              app.windows.allSatisfy({ !$0.isVisible }),
              window.attachedSheet == nil, app.modalWindow == nil else { throw error("Offscreen invariant violated after benchmarks") }
        guard let data = bitmap.representation(using:.png,properties:[:]), !data.isEmpty else { throw error("PNG encoding failed") }
        var elements: [[String:Any]] = [], topicFrames: [[String:Any]] = [], imageFrames: [[String:Any]] = []
        var annotationFrames: [String:[[String:Any]]] = ["callouts":[], "boundaryLabels":[], "summaryLabels":[]]
        func visit(_ v: NSView, depth:Int) {
            guard !v.isHiddenOrHasHiddenAncestor else { return }
            if let canvas = v as? MapCanvas,
               canvas.store?.workspaceMode != canvas.workspaceRole.rawValue { return }
            let converted = v.convert(v.bounds,to:host)
            let r = host.isFlipped ? converted : CGRect(x:converted.minX,y:CGFloat(height)-converted.maxY,width:converted.width,height:converted.height)
            if r.width > 0 && r.height > 0 && !v.isHidden {
                var item: [String:Any] = ["class":String(describing:type(of:v)), "bounds":rect(r), "depth":depth]
                if let label = v.accessibilityLabel(), !label.isEmpty { item["label"] = label }
                elements.append(item)
                if let canvas = v as? MapCanvas {
                    for (id,bounds) in canvas.snapshotTopicFrames().sorted(by:{$0.key.uuidString<$1.key.uuidString}) {
                        let global = canvas.convert(bounds,to:host)
                        let frame = host.isFlipped ? global : CGRect(x:global.minX,y:CGFloat(height)-global.maxY,width:global.width,height:global.height)
                        topicFrames.append(["id":id.uuidString,"bounds":rect(frame)])
                    }
                    for (id,bounds) in canvas.snapshotImageFrames().sorted(by:{$0.key.uuidString<$1.key.uuidString}) {
                        let global = canvas.convert(bounds,to:host)
                        let frame = host.isFlipped ? global : CGRect(x:global.minX,y:CGFloat(height)-global.maxY,width:global.width,height:global.height)
                        imageFrames.append(["id":id.uuidString,"bounds":rect(frame)])
                    }
                    for (kind, frames) in canvas.snapshotAnnotationFrames() {
                        for (id,bounds) in frames.sorted(by:{$0.key.uuidString<$1.key.uuidString}) {
                            let global = canvas.convert(bounds,to:host)
                            let frame = host.isFlipped ? global : CGRect(x:global.minX,y:CGFloat(height)-global.maxY,width:global.width,height:global.height)
                            annotationFrames[kind, default:[]].append(["id":id.uuidString,"bounds":rect(frame)])
                        }
                    }
                }
            }
            for sub in v.subviews { visit(sub,depth:depth+1) }
        }
        visit(host,depth:0)
        var nativeChromeReport: [String: Any]?
        if nativeChrome {
            guard let frameView = window.contentView?.superview,
                  frameView.window === window,
                  let nativeTitlebar = WorkspaceWindowConfiguration.nativeTitlebarFrame(in: window) else {
                throw error("Real native window frame or titlebar container is unavailable")
            }
            func topLeft(_ bounds: CGRect, in view: NSView) -> CGRect {
                view.isFlipped ? bounds : CGRect(x: bounds.minX, y: view.bounds.maxY - bounds.maxY,
                                                width: bounds.width, height: bounds.height)
            }
            // Read actual standard-control state after the final native frame
            // layout, so metadata and the following capture share one layout.
            frameView.layoutSubtreeIfNeeded()
            try requireNativeViewport("native frame capture")
            var buttons: [String: [String: Any]] = [:]
            let kinds: [(String, NSWindow.ButtonType)] = [
                ("close", .closeButton), ("minimize", .miniaturizeButton), ("zoom", .zoomButton)
            ]
            for (name, kind) in kinds {
                guard let button = window.standardWindowButton(kind), button.window === window else {
                    throw error("Missing actual native window button: " + name)
                }
                let bounds = topLeft(host.convert(button.bounds, from: button), in: host)
                guard bounds.minX.isFinite, bounds.minY.isFinite, bounds.width.isFinite, bounds.height.isFinite,
                      bounds.width > 0, bounds.height > 0 else { throw error("Invalid native window button bounds") }
                buttons[name] = ["bounds": rect(bounds), "hidden": button.isHiddenOrHasHiddenAncestor,
                                 "enabled": button.isEnabled, "class": String(describing: type(of: button)),
                                 "belongsToHost": button.window === window]
            }
            let frameBounds = frameView.bounds
            guard frameBounds.width.isFinite, frameBounds.height.isFinite,
                  frameBounds.width > 0, frameBounds.height > 0,
                  frameBounds.width <= 8192, frameBounds.height <= 4320 else {
                throw error("Invalid native frame capture bounds")
            }
            let chromeWidth = Int((frameBounds.width * CGFloat(scale)).rounded(.up))
            let chromeHeight = Int((frameBounds.height * CGFloat(scale)).rounded(.up))
            guard chromeWidth * chromeHeight <= 60_000_000,
                  let chromeBitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: chromeWidth, pixelsHigh: chromeHeight,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw error("Could not allocate native chrome bitmap within the pixel budget")
            }
            chromeBitmap.size = frameBounds.size
            frameView.cacheDisplay(in: frameBounds, to: chromeBitmap)
            guard !window.isVisible, app.activationPolicy() == .prohibited,
                  app.windows.allSatisfy({ !$0.isVisible }), window.attachedSheet == nil,
                  app.modalWindow == nil else { throw error("Offscreen invariant violated during native chrome capture") }
            guard let chromeData = chromeBitmap.representation(using: .png, properties: [:]), !chromeData.isEmpty else {
                throw error("Native chrome PNG encoding failed")
            }
            let chromeURL = URL(fileURLWithPath: output).deletingPathExtension().appendingPathExtension("chrome.png").standardizedFileURL
            guard chromeURL != URL(fileURLWithPath: geometry).standardizedFileURL else {
                throw error("Native chrome PNG and geometry paths must differ")
            }
            try chromeData.write(to: chromeURL, options: .atomic)
            nativeChromeReport = [
                "enabled": true, "coordinateSpace": "top-left outer content logical points",
                "titlebarLeadingInset": Double(documents?.titlebarLeadingInset ?? 0),
                "nativeTitlebarBounds": rect(topLeft(host.convert(nativeTitlebar, from: nil), in: host)),
                "titlebarReservedTopInset": Double(WorkspaceWindowConfiguration.reservedTopInset(in: window)),
                "home": try documents.map { try UISnapshotDocumentActions.nativeHomeEvidence(host: host, documents: $0, recorder: recorder) } ?? [:],
                "titleVisibility": window.titleVisibility == .hidden ? "hidden" : "visible",
                "titlebarAppearsTransparent": window.titlebarAppearsTransparent,
                "windowStyle": ["titled": window.styleMask.contains(.titled), "closable": window.styleMask.contains(.closable),
                                "miniaturizable": window.styleMask.contains(.miniaturizable), "resizable": window.styleMask.contains(.resizable),
                                "fullSizeContentView": window.styleMask.contains(.fullSizeContentView)],
                "contentBounds": rect(host.bounds),
                "contentLayoutRect": rect(topLeft(host.convert(window.contentLayoutRect, from: nil), in: host)),
                "windowFrame": rect(window.frame), "buttons": buttons,
                "capture": ["png": chromeURL.path, "logicalWidth": frameBounds.width, "logicalHeight": frameBounds.height,
                            "pixelWidth": chromeWidth, "pixelHeight": chromeHeight, "scale": scale,
                            "scope": "Actual NSWindow frame-view cacheDisplay, including native standard buttons; CPU raster only"]
            ]
        }
        var report: [String:Any] = [
            "scene":scene,"appearance":appearance,"scale":scale,"width":width,"height":height,
            "pixelWidth":bitmap.pixelsWide,"pixelHeight":bitmap.pixelsHigh,
            "windowVisible":window.isVisible,"activationPolicy":"prohibited",
            "processIdentity": ["bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
                                "backgroundOnly": true,
                                "initialActivationPolicy": initialActivationPolicy.rawValue],
            "png":output,"geometry":geometry,"coordinateSpace":"top-left logical points",
            "elements":elements,"topics":topicFrames,"images":imageFrames,"annotations":annotationFrames,"namedElements":recorder.frames.mapValues(rect),
            "benchmark":benchmark,"sheet":currentStore()?.sheet.title ?? "",
            "renderQoS": ["requestedMode": renderQoS.rawValue, "scope": UISnapshotRenderQoS.scope,
                          "observationKind": UISnapshotRenderQoS.observationKind,
                          "setupAndRestorationOutsideTimers": true,
                          "nativeMotionTickCount": (actionReport?["steps"] as? [[String: Any]])?.filter {
                              $0["action"] as? String == "motion-tick"
                          }.count ?? 0],
            "topicCount":currentStore()?.sheet.allTopics.count ?? 0
        ]
        if let nativeChromeReport { report["nativeChrome"] = nativeChromeReport }
        if let actionReport { report["actions"] = actionReport }
        if let pitchMotionReport {
            report["pitchMotion"] = pitchMotionReport
            guard let stage = recorder.frames["pitch.slide"] else { throw error("Pitch stage geometry is unavailable") }
            report["stageBounds"] = rect(stage)
            report["stagePixels"] = try UISnapshotMotionFrame.stagePixelContent(png: data, bounds: stage, scale: scale)
        }
        if let workspaceActionReport { report["workspaceActions"] = workspaceActionReport }
        if let documentActionReport { report["documentActions"] = documentActionReport }
        if let documents {
            report["documentState"] = try UISnapshotDocumentActions.state(documents:documents,host:host,recorder:recorder)
        }
        let reportData = try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys])
        try data.write(to:URL(fileURLWithPath:output),options:.atomic)
        try reportData.write(to:URL(fileURLWithPath:geometry),options:.atomic)
        print(json ? String(decoding:reportData,as:UTF8.self) : output)
    }
}


/// Shared whole-host raster capture for deterministic production transition
/// samplers. Callers advance their own actual presenter; this code only records it.
@MainActor enum UISnapshotMotionFrame {
    /// Decode the encoded artifact, not the renderer's model or pre-encoding
    /// bitmap. The caller supplies the recorded stage bounds in top-left host
    /// coordinates; the inset excludes the stage border and surrounding chrome.
    static func stagePixelContent(png: Data, bounds: CGRect, scale: Int) throws -> [String: Any] {
        func failure(_ message: String) -> NSError {
            NSError(domain: "AexusMind.MotionPixels", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard (1...3).contains(scale), bounds.minX.isFinite, bounds.minY.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 24, bounds.height > 24,
              let decoded = NSBitmapImageRep(data: png) else {
            throw failure("Pitch stage pixel probe requires valid recorded bounds and an encoded PNG")
        }
        let crop = bounds.insetBy(dx: 12, dy: 12)
        let x0 = max(0, Int((crop.minX * CGFloat(scale)).rounded(.up)))
        let y0 = max(0, Int((crop.minY * CGFloat(scale)).rounded(.up)))
        let x1 = min(decoded.pixelsWide, Int((crop.maxX * CGFloat(scale)).rounded(.down)))
        let y1 = min(decoded.pixelsHigh, Int((crop.maxY * CGFloat(scale)).rounded(.down)))
        guard x1 > x0, y1 > y0 else { throw failure("Pitch stage lies outside the encoded PNG") }
        let step = max(1, Int(ceil(sqrt(Double((x1 - x0) * (y1 - y0)) / 60_000))))
        var count = 0, opaque = 0, visible = 0
        var checksum: UInt64 = 14_695_981_039_346_656_037
        var histogram: [Int: Int] = [:]
        var minima = [Double](repeating: 1, count: 3)
        var maxima = [Double](repeating: 0, count: 3)
        for y in stride(from: y0 + step / 2, to: y1, by: step) {
            for x in stride(from: x0 + step / 2, to: x1, by: step) {
                guard let color = decoded.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    throw failure("Could not read a decoded Pitch stage pixel")
                }
                let rgb = [Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent)]
                let alpha = Double(color.alphaComponent)
                guard rgb.allSatisfy(\.isFinite), alpha.isFinite else {
                    throw failure("Encoded Pitch stage contains nonfinite color values")
                }
                count += 1
                // A stable scan-order checksum verifies that visible stage
                // pixels change between phases and stay fixed at retarget t0.
                // Premultiplication ignores meaningless transparent RGB bytes.
                for component in [rgb[0] * alpha, rgb[1] * alpha, rgb[2] * alpha, alpha] {
                    let byte = UInt64((min(1, max(0, component)) * 255).rounded())
                    checksum = (checksum ^ byte) &* 1_099_511_628_211
                }
                if alpha >= 0.99 { opaque += 1 }
                // Transparent RGB bytes are immaterial and must never make an
                // erased stage look like valid visible image variation.
                guard alpha >= 0.05 else { continue }
                visible += 1
                var bucket = 0
                for channel in 0..<3 {
                    let value = min(1, max(0, rgb[channel]))
                    minima[channel] = min(minima[channel], value)
                    maxima[channel] = max(maxima[channel], value)
                    bucket = (bucket << 4) | min(15, Int(value * 16))
                }
                histogram[bucket, default: 0] += 1
            }
        }
        guard count > 0 else { throw failure("Pitch stage pixel probe sampled an empty crop") }
        let dominant = histogram.values.max() ?? 0
        let ranges = zip(minima, maxima).map { pair in visible > 0 ? pair.1 - pair.0 : 0 }
        return [
            "source": "decoded encoded PNG; recorded pitch.slide bounds with 12 pt inset",
            "coordinateSpace": "top-left encoded pixel coordinates",
            "crop": ["x": x0, "y": y0, "width": x1 - x0, "height": y1 - y0],
            "sampleStepPixels": step, "sampleCount": count,
            "pixelChecksum": String(format: "%016llx", checksum),
            "checksumKind": "FNV-1a64 of sampled decoded premultiplied RGBA8 in scan order",
            "opaqueFraction": Double(opaque) / Double(count),
            "visibleFraction": Double(visible) / Double(count),
            "quantizedColorCount": histogram.count,
            "nonDominantFraction": Double(visible - dominant) / Double(count),
            "channelRanges": ranges, "maximumChannelRange": ranges.max() ?? 0
        ]
    }

    static func capture(host: NSView, path: String, scale: Int = 2,
                        stageBounds: CGRect? = nil,
                        metadata: [String: Any]) throws -> [String: Any] {
        func failure(_ message: String) -> NSError {
            NSError(domain: "AexusMind.MotionFrame", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message])
        }
        let app = NSApplication.shared
        func requireHidden() throws {
            guard let window = host.window, !window.isVisible,
                  app.activationPolicy() == .prohibited,
                  app.windows.allSatisfy({ !$0.isVisible && $0.attachedSheet == nil }),
                  app.modalWindow == nil else {
                throw failure("Transition capture requires the prohibited hidden host")
            }
        }
        try requireHidden()
        let destination = URL(fileURLWithPath: path).standardizedFileURL
        let geometry = destination.deletingPathExtension().appendingPathExtension("json")
        guard (1...3).contains(scale), destination.pathExtension.lowercased() == "png",
              !FileManager.default.fileExists(atPath: destination.path),
              !FileManager.default.fileExists(atPath: geometry.path) else {
            throw failure("Transition capture requires a valid scale and unused PNG/JSON paths")
        }
        host.layoutSubtreeIfNeeded()
        let width = Int((host.bounds.width * CGFloat(scale)).rounded(.up))
        let height = Int((host.bounds.height * CGFloat(scale)).rounded(.up))
        guard width > 0, height > 0, width <= 12288, height <= 6480,
              width * height <= 60_000_000,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw failure("Transition bitmap exceeds the pixel budget")
        }
        bitmap.size = host.bounds.size
        let began = ContinuousClock.now
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let duration = began.duration(to: .now)
        try requireHidden()
        guard let png = bitmap.representation(using: .png, properties: [:]), !png.isEmpty else {
            throw failure("Transition PNG encoding failed")
        }
        var report = metadata
        report["png"] = destination.path
        report["geometry"] = geometry.path
        report["scale"] = scale
        report["width"] = host.bounds.width
        report["height"] = host.bounds.height
        report["pixelWidth"] = width
        report["pixelHeight"] = height
        report["windowVisible"] = false
        report["activationPolicy"] = "prohibited"
        report["appearance"] = host.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        report["captureMilliseconds"] = Double(duration.components.seconds) * 1000 +
            Double(duration.components.attoseconds) / 1e15
        report["timingScope"] = "whole-host CPU raster capture; excludes compositor and physical display pacing"
        if let stageBounds {
            report["stageBounds"] = ["x": stageBounds.minX, "y": stageBounds.minY,
                                     "width": stageBounds.width, "height": stageBounds.height]
            report["stagePixels"] = try stagePixelContent(png: png, bounds: stageBounds, scale: scale)
        }
        try png.write(to: destination, options: .atomic)
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: geometry, options: .atomic)
        return report
    }
}


/// Advances the same camera/emphasis presentation consumed by PitchStage.
/// Selection is a production store route, not a synthesized physical key event.
@MainActor enum UISnapshotPitchMotion {
    static func run(path: String, host: NSView, window: NSWindow, store: MindStore,
                    capture: PitchMotionCapture, recorder: SnapshotGeometryRecorder,
                    settle: () -> Void, resolve: (String) throws -> UUID) throws -> [String: Any] {
        func failure(_ message: String) -> NSError {
            NSError(domain: "AexusMind.PitchMotion", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message])
        }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))
        let steps: [[String: Any]]
        if let array = object as? [[String: Any]] { steps = array }
        else if let document = object as? [String: Any], Set(document.keys).isSubset(of: ["version", "steps"]),
                (document["version"] as? Int ?? 1) == 1,
                let array = document["steps"] as? [[String: Any]] { steps = array }
        else { throw failure("Expected Pitch motion array or {version:1,steps:[...]}") }
        guard !steps.isEmpty, steps.count <= 60 else { throw failure("Pitch motion requires 1...60 steps") }
        guard capture.begin(in: window) else {
            throw failure("Could not begin Pitch capture; host attachment or Reduce Motion may prevent it")
        }
        defer { capture.end() }
        var frames: [[String: Any]] = []
        for (index, step) in steps.enumerated() {
            guard Set(step.keys).isSubset(of: ["select", "time", "path", "opacityTopics", "label"]),
                  let number = step["time"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite,
                  (0...60).contains(number.doubleValue), let destination = step["path"] as? String else {
                throw failure("Pitch step \(index + 1) needs a finite time, PNG path and known fields")
            }
            if let raw = step["select"] {
                guard let reference = raw as? String else { throw failure("Pitch select requires a topic reference") }
                store.select(try resolve(reference))
                settle()
            }
            let topics: [String]
            if let raw = step["opacityTopics"] {
                guard let references = raw as? [String], references.count <= 5000 else {
                    throw failure("Pitch opacityTopics requires a topic reference array")
                }
                topics = references
            } else { topics = [] }
            let elapsed = number.doubleValue
            let began = ContinuousClock.now
            guard capture.sample(at: elapsed) else { throw failure("Pitch samples need a nondecreasing hidden clock") }
            let duration = began.duration(to: .now)
            settle()
            var opacity: [String: Double] = [:]
            for reference in topics {
                let id = try resolve(reference)
                guard let value = capture.nodeOpacity(for: id), value.isFinite else {
                    throw failure("Pitch opacity sample is unavailable for " + reference)
                }
                opacity[id.uuidString] = value
            }
            guard let stage = recorder.frames["pitch.slide"] else {
                throw failure("Pitch sample has no recorded stage geometry")
            }
            let frame = try UISnapshotMotionFrame.capture(host: host, path: destination, scale: 2, stageBounds: stage,
                metadata: [
                    "kind": "production Pitch camera and spotlight vectors, manually sampled; not physical display FPS",
                    "time": elapsed, "motion": capture.diagnostics(), "nodeOpacity": opacity,
                    "label": step["label"] as? String ?? "Pitch sample",
                    "updateMilliseconds": Double(duration.components.seconds) * 1000 +
                        Double(duration.components.attoseconds) / 1e15
                ])
            frames.append(frame)
        }
        return ["passed": true, "frameCount": frames.count, "frames": frames,
                "delivery": "MindStore.select into the actual PresentationView, same production camera/emphasis interpolator",
                "windowVisible": false, "activationPolicy": "prohibited",
                "scope": "CPU model sampling and real hidden host raster; excludes compositor and physical refresh"]
    }
}
