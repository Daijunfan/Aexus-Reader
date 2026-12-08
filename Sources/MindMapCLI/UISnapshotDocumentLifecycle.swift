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

// Weak ownership and resident-memory evidence for repeated document lifecycles.
extension UISnapshotDocumentActions {
    @MainActor final class LifecycleProbe {
        let documentID: UUID
        let storeIdentity: String
        let canvasIdentity: String
        let hostIdentity: String
        weak var document: WorkspaceDocument?
        weak var store: MindStore?
        weak var canvas: MapCanvas?
        weak var host: NSView?

        init(document: WorkspaceDocument, canvas: MapCanvas, host: NSView) {
            documentID = document.id
            storeIdentity = String(describing: ObjectIdentifier(document.store))
            canvasIdentity = String(describing: ObjectIdentifier(canvas))
            hostIdentity = String(describing: ObjectIdentifier(host))
            self.document = document
            store = document.store
            self.canvas = canvas
            self.host = host
        }

        var released: Bool { document == nil && store == nil && canvas == nil && host == nil }

        func releaseState() -> [String: Bool] {
            ["document": document == nil, "store": store == nil,
             "canvas": canvas == nil, "host": host == nil]
        }

        func report(passes: Int) -> [String: Any] {
            ["documentID": documentID.uuidString, "storeIdentity": storeIdentity,
             "canvasIdentity": canvasIdentity, "hostIdentity": hostIdentity,
             "releasePasses": passes, "released": releaseState()]
        }
    }

    static func currentResidentBytes() throws -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            throw failure("Could not sample current process RSS: task_info \(result)")
        }
        return UInt64(info.resident_size)
    }

    static func lifecycleSoak(
        cycles: Int, warmup: Int, host: NSView, documents: WorkspaceDocuments,
        recorder: SnapshotGeometryRecorder,
        settle: (String) throws -> Void, check: (Bool, String) throws -> Void
    ) throws -> [String: Any] {
        let window = try hiddenWindow(host: host, phase: "lifecycle soak entry")
        try check(documents.documents.isEmpty && documents.isHome,
                  "Lifecycle soak must start at empty Home")
        try check(window.styleMask.contains(.titled) && window.styleMask.contains(.closable) &&
                  window.standardWindowButton(.closeButton)?.isEnabled == true,
                  "Lifecycle soak requires a real titled close control; use --native-chrome")
        let started = ProcessInfo.processInfo.systemUptime
        guard let releaseBitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw failure("Could not allocate the reusable lifecycle render bitmap")
        }
        var committedFrames = 0
        func commitHiddenFrame(_ phase: String) throws {
            try hiddenWindow(host: host, phase: phase + " before render commit")
            host.displayIfNeeded()
            host.cacheDisplay(in: host.bounds, to: releaseBitmap)
            CATransaction.flush()
            committedFrames += 1
            try hiddenWindow(host: host, phase: phase + " after render commit")
        }
        // Include the reusable bitmap in the measured baseline. A hidden
        // SwiftUI host otherwise defers its display-graph commit until capture.
        try autoreleasepool { try commitHiddenFrame("lifecycle baseline") }
        let baseline = try currentResidentBytes()
        var sampledPeak = baseline
        var closedRSS: [UInt64] = []
        var rows: [[String: Any]] = []
        let releasePassLimit = 10

        func createAndMount(_ label: String) throws -> LifecycleProbe {
            let id = try autoreleasepool { try documents.newDocument() }
            try autoreleasepool { try settle(label + " mount") }
            return try autoreleasepool {
                guard let document = documents.activeDocument, document.id == id,
                      let canvas = attachedCanvas(in: host, store: document.store, window: window) else {
                    throw failure(label + " did not mount its actual native canvas")
                }
                var ancestor = canvas.superview
                while let candidate = ancestor, candidate !== host {
                    if candidate is NSHostingView<AnyView>, candidate.window === window {
                        return LifecycleProbe(document: document, canvas: canvas, host: candidate)
                    }
                    ancestor = candidate.superview
                }
                throw failure(label + " has no independent inner NSHostingView")
            }
        }

        func requireRelease(_ probe: LifecycleProbe, _ label: String) throws -> Int {
            let id = probe.documentID.uuidString
            var passes = 0
            repeat {
                // Creation and close helper stacks have returned before these
                // run-loop passes and their separate autorelease pools drain.
                try autoreleasepool {
                    try settle(label + " release")
                    // Complete the real deleted-row render transaction before
                    // checking weak references; this does not extend the wait.
                    try commitHiddenFrame(label)
                }
                passes += 1
                if autoreleasepool(invoking: {
                    probe.released && recorder.frames["documents.tab." + id] == nil &&
                    recorder.frames["documents.close." + id] == nil
                }) { break }
            } while passes < releasePassLimit
            let state = probe.releaseState()
            let tabPresent = recorder.frames["documents.tab." + id] != nil
            let closePresent = recorder.frames["documents.close." + id] != nil
            let listed = documents.documents.contains { $0.id == probe.documentID }
            for kind in ["document", "store", "canvas", "host"] {
                try check(state[kind] == true,
                          "\(label) retained \(kind) after \(passes) settled pools: \(state)" +
                          " [listed=\(listed), namedTab=\(tabPresent), namedClose=\(closePresent)]")
            }
            try check(!tabPresent && !closePresent, label + " left closed-tab geometry registered")
            return passes
        }

        for cycle in 1...cycles {
            let label = "Lifecycle cycle \(cycle)"
            let a = try createAndMount(label + " A")
            let b = try createAndMount(label + " B")
            try check(documents.documents.count == 2 && documents.activeID == b.documentID,
                      label + " did not retain A while mounting B")
            try check(a.store != nil && b.store != nil && a.store !== b.store &&
                      a.canvas != nil && b.canvas != nil && a.canvas !== b.canvas &&
                      a.host != nil && b.host != nil && a.host !== b.host,
                      label + " did not create independent native objects")
            try check(a.host?.window == nil && b.host?.window === window,
                      label + " did not detach the inactive document host")
            let mountedRSS = try currentResidentBytes()

            try autoreleasepool {
                try check(try documents.close(a.documentID, decision: .discard),
                          label + " refused inactive A close")
            }
            let inactivePasses = try requireRelease(a, label + " inactive A")
            try check(documents.documents.count == 1 && documents.activeID == b.documentID &&
                      b.store != nil && b.canvas?.window === window && b.host?.window === window,
                      label + " inactive close damaged the surviving B host")
            let inactiveRSS = try currentResidentBytes()

            try autoreleasepool {
                guard let store = b.store, !store.isDirty else {
                    throw failure(label + " requires the clean active B store for native close")
                }
                WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                    window.performClose(nil)
                }
            }
            let activePasses = try requireRelease(b, label + " active B")
            try check(documents.documents.isEmpty && documents.isHome && documents.activeID == nil,
                      label + " last native close did not return to empty Home")
            try check(host.window === window, label + " replaced the native shell window")
            let resident = try currentResidentBytes()
            closedRSS.append(resident)
            sampledPeak = max(sampledPeak, max(mountedRSS, max(inactiveRSS, resident)))
            rows.append([
                "cycle": cycle, "phase": cycle <= warmup ? "warmup" : "measured",
                "seconds": ProcessInfo.processInfo.systemUptime - started,
                "mountedResidentBytes": mountedRSS, "inactiveClosedResidentBytes": inactiveRSS,
                "closedResidentBytes": resident,
                "inactive": a.report(passes: inactivePasses), "activeLast": b.report(passes: activePasses)
            ])
        }
        let measured = Array(closedRSS.dropFirst(warmup))
        return [
            "passed": true, "allReleased": true,
            "cycles": cycles, "warmupCycles": warmup, "measuredCycles": measured.count,
            "documentsCreated": cycles * 2, "nativeMounts": cycles * 2,
            "inactiveCloses": cycles, "activeLastCloses": cycles,
            "weakReleaseCheckCount": cycles * 8, "releasePassLimit": releasePassLimit,
            "closedTabGeometryCheckCount": cycles * 2,
            "releaseRender": [
                "kind": "real outer-host cacheDisplay and CATransaction.flush in each settled pool",
                "reusableBitmap": true, "committedFrames": committedFrames,
                "pixelWidth": releaseBitmap.pixelsWide, "pixelHeight": releaseBitmap.pixelsHigh
            ],
            "processID": Int(ProcessInfo.processInfo.processIdentifier),
            "windowIdentity": String(describing: ObjectIdentifier(window)),
            "closePath": "WorkspaceDocuments.close inactive; native NSWindow.performClose active-last",
            "rssMetric": "mach_task_basic_info.resident_size; current process bytes",
            "rssInterpretation": "Sampled RSS includes the reusable bitmap, caches, allocator retention and small report rows; it is not a leak gate.",
            "baselineResidentBytes": baseline, "finalResidentBytes": closedRSS.last ?? baseline,
            "sampledPeakResidentBytes": sampledPeak,
            "postWarmupFirstResidentBytes": measured.first ?? baseline,
            "postWarmupMinResidentBytes": measured.min() ?? baseline,
            "postWarmupMaxResidentBytes": measured.max() ?? baseline,
            "postWarmupDeltaResidentBytes": Int64(measured.last ?? baseline) - Int64(measured.first ?? baseline),
            "rows": rows, "windowVisible": false, "activationPolicy": "prohibited",
            "physicalInput": false
        ]
    }

}
