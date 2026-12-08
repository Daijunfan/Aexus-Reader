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

// Native chrome geometry and in-process control delivery in a never-ordered window.
extension UISnapshotDocumentActions {
    static func attachedCanvas(in view: NSView, store: MindStore, window: NSWindow) -> MapCanvas? {
        if let canvas = view as? MapCanvas, canvas.store === store, canvas.window === window,
           !canvas.isHiddenOrHasHiddenAncestor,
           canvas.workspaceRole.rawValue == store.workspaceMode,
           canvas.bounds.width > 0, canvas.bounds.height > 0 {
            return canvas
        }
        for child in view.subviews {
            if let canvas = attachedCanvas(in: child, store: store, window: window) { return canvas }
        }
        return nil
    }

    static func frame(_ rect: CGRect) -> [String: Double] {
        ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
    }

    @discardableResult
    static func hiddenWindow(host: NSView, phase: String) throws -> NSWindow {
        let app = NSApplication.shared
        guard let window = host.window else {
            throw failure("Document replay lost its host window [phase=\(phase)]")
        }
        let visible = app.windows.filter(\.isVisible)
        let sheets = app.windows.filter { $0.attachedSheet != nil || $0.sheetParent != nil }
        guard app.activationPolicy() == .prohibited, !window.isVisible, visible.isEmpty,
              window.attachedSheet == nil, window.sheetParent == nil,
              sheets.isEmpty, app.modalWindow == nil else {
            throw failure("Document replay requires prohibited activation and no visible windows or dialogs" +
                " [phase=\(phase), activationPolicy=\(app.activationPolicy().rawValue)," +
                " hostVisible=\(window.isVisible), visibleWindowCount=\(visible.count)," +
                " visibleWindowClasses=\(visible.map { String(describing: type(of: $0)) })," +
                " sheetWindowCount=\(sheets.count), modalWindow=\(app.modalWindow != nil)]")
        }
        return window
    }

    static let geometryTolerance: CGFloat = 0.001

    static func finiteFrame(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.width > 0 && rect.height > 0 &&
            rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
    }

    static func containsFrame(_ outer: CGRect, _ inner: CGRect) -> Bool {
        finiteFrame(outer) && finiteFrame(inner) &&
            outer.insetBy(dx: -geometryTolerance, dy: -geometryTolerance).contains(inner)
    }

    static func intersectionFrame(_ lhs: CGRect, _ rhs: CGRect) -> CGRect {
        let overlap = lhs.intersection(rhs)
        return overlap.isNull || overlap.isEmpty ? .zero : overlap
    }

    /// Check the complete rectangle at every ancestor. A view that draws beyond
    /// an unclipped ancestor can still fail that ancestor's native hit test.
    static func ancestorExposure(_ rect: CGRect, in view: NSView,
                                         through frameView: NSView) -> (passed: Bool, checks: [[String: Any]]) {
        guard let window = view.window, frameView.window === window else {
            return (false, [["viewClass": String(reflecting: type(of: view)), "attached": false]])
        }
        var checks: [[String: Any]] = []
        var current: NSView? = view
        var passed = true
        var reachedFrame = false
        while let ancestor = current {
            let converted = view.convert(rect, to: ancestor)
            let contained = containsFrame(ancestor.bounds, converted)
            let attached = ancestor.window === frameView.window
            let unhidden = !ancestor.isHidden && ancestor.alphaValue > 0
            passed = passed && contained && attached && unhidden
            checks.append([
                "viewClass": String(reflecting: type(of: ancestor)),
                "bounds": frame(ancestor.bounds), "targetFrame": frame(converted),
                "contained": contained, "attached": attached, "unhidden": unhidden,
                "alpha": Double(ancestor.alphaValue)
            ])
            if ancestor === frameView {
                reachedFrame = true
                break
            }
            current = ancestor.superview
        }
        return (passed && reachedFrame, checks)
    }

    struct NativeRegion {
        let logicalFrame: CGRect
        let hostFrame: CGRect
        let windowFrame: CGRect
        let exposed: Bool
        let ancestorChecks: [[String: Any]]
    }

    static func namedRegion(_ name: String, host: NSView, frameView: NSView,
                                    recorder: SnapshotGeometryRecorder) throws -> NativeRegion {
        guard let logical = recorder.frames[name], finiteFrame(logical) else {
            throw failure("Named control has no finite live geometry: " + name)
        }
        var native = logical
        if !host.isFlipped {
            native.origin.y = host.bounds.minY + host.bounds.maxY - logical.maxY
        }
        let windowFrame = host.convert(native, to: nil)
        guard finiteFrame(windowFrame) else {
            throw failure("Named control has no finite window geometry: " + name)
        }
        let exposure = ancestorExposure(native, in: host, through: frameView)
        return NativeRegion(logicalFrame: logical, hostFrame: native, windowFrame: windowFrame,
                            exposed: exposure.passed, ancestorChecks: exposure.checks)
    }

    static func controlIdentifier(_ name: String) -> String {
        if name.hasPrefix("gallery.card.") {
            return "template-" + String(name.dropFirst("gallery.card.".count))
        }
        if name.hasPrefix("documents.tab.") {
            return "documents.activate." + String(name.dropFirst("documents.tab.".count))
        }
        return name
    }

    /// Search only the actual hit-result ancestry, never an unrelated button
    /// elsewhere in the tree. NativeActionButtonStyle intentionally draws its
    /// label behind a transparent NSButton, so isTransparent is not a failure.
    static func hitButton(_ recipient: NSView?, identifier: String, host: NSView) -> NSButton? {
        var current = recipient
        while let view = current, view === host || view.isDescendant(of: host) {
            if let button = view as? NSButton, button.accessibilityIdentifier() == identifier {
                return button
            }
            if view === host { break }
            current = view.superview
        }
        return nil
    }

    static func frameRootHit(_ point: CGPoint, host: NSView, frameView: NSView) -> NSView? {
        // hitTest takes its receiver's SUPERview coordinates. A nil superview
        // means window-base coordinates, not an invented frame-local origin.
        frameView.hitTest(host.convert(point, to: frameView.superview))
    }

    static func inspectNativeHome(host: NSView,
                                          recorder: SnapshotGeometryRecorder) throws -> [String: Any] {
        let window = try hiddenWindow(host: host, phase: "native Home inspection")
        guard let content = window.contentView, let frameView = content.superview,
              frameView !== host, frameView.window === window else {
            throw failure("Native Home inspection requires the original contentView.superview frame root")
        }
        guard let titlebar = WorkspaceWindowConfiguration.nativeTitlebarFrame(in: window),
              finiteFrame(titlebar) else {
            throw failure("Native Home inspection found no measured native titlebar interception container")
        }
        let home = try namedRegion("documents.home", host: host, frameView: frameView, recorder: recorder)
        let bar = try namedRegion("documents.tabs", host: host, frameView: frameView, recorder: recorder)
        let center = CGPoint(x: home.hostFrame.midX, y: home.hostFrame.midY)
        let recipient = frameRootHit(center, host: host, frameView: frameView)
        let hitInHost = recipient.map {
            $0.window === window && !$0.isHiddenOrHasHiddenAncestor &&
                ($0 === host || $0.isDescendant(of: host))
        } ?? false
        let button = hitButton(recipient, identifier: "documents.home", host: host)
        let buttonExposure = button.map {
            ancestorExposure($0.bounds, in: $0, through: frameView)
        }
        let buttonWindowFrame = button.map { $0.convert($0.bounds, to: nil) }
        let buttonContainsHome = buttonWindowFrame.map {
            containsFrame($0, home.windowFrame)
        } ?? false
        let buttonEnabled = button?.isEnabled == true && button?.window === window
        let homeIntersection = intersectionFrame(home.windowFrame, titlebar)
        let barIntersection = intersectionFrame(bar.windowFrame, titlebar)
        let contentWindowBounds = content.convert(content.bounds, to: nil)
        let homeInBar = containsFrame(bar.windowFrame, home.windowFrame)
        let homeInLayout = containsFrame(contentWindowBounds, home.windowFrame)
        let barInLayout = containsFrame(contentWindowBounds, bar.windowFrame)
        let barHeightMatches = abs(bar.logicalFrame.height -
            WorkspaceWindowConfiguration.documentBarHeight) <= geometryTolerance

        var lights: [[String: Any]] = []
        var trafficLightsVisible = true
        var homeClearsTrafficLights = true
        let buttonKinds: [(String, NSWindow.ButtonType)] = [
            ("close", .closeButton), ("minimize", .miniaturizeButton), ("zoom", .zoomButton)
        ]
        for (name, kind) in buttonKinds {
            guard let light = window.standardWindowButton(kind) else {
                trafficLightsVisible = false
                lights.append(["name": name, "present": false, "fullyVisible": false])
                continue
            }
            let exposure = ancestorExposure(light.bounds, in: light, through: frameView)
            let attached = light.window === window
            let unhidden = !light.isHiddenOrHasHiddenAncestor && light.alphaValue > 0
            let visible = attached && unhidden && exposure.passed
            trafficLightsVisible = trafficLightsVisible && visible
            if attached {
                let lightWindowFrame = light.convert(light.bounds, to: nil)
                if !intersectionFrame(home.windowFrame, lightWindowFrame).isEmpty {
                    homeClearsTrafficLights = false
                }
            }
            lights.append([
                "name": name, "present": true, "attached": attached, "unhidden": unhidden,
                "enabled": light.isEnabled, "fullyVisible": visible,
                "frame": attached ? frame(light.convert(light.bounds, to: nil)) as Any : NSNull(),
                "ancestorChecks": exposure.checks
            ])
        }
        // Unified native mind-map titlebar places DocumentTabsBar at y = 0
        // alongside the traffic lights; Home must stay clear of traffic lights.
        let homeClear = homeClearsTrafficLights
        let barClear = barInLayout

        // The center is the dispatch target. Additional interior samples expose
        // sibling overlays without claiming that a finite sample proves every pixel.
        var hitSamples: [[String: Any]] = []
        var samplesMatch = button != nil
        let sampleFractions: [(CGFloat, CGFloat)] = [
            (0.5, 0.5), (0.1, 0.5), (0.9, 0.5), (0.5, 0.1), (0.5, 0.9)
        ]
        for (x, y) in sampleFractions {
            let point = CGPoint(x: home.hostFrame.minX + home.hostFrame.width * x,
                                y: home.hostFrame.minY + home.hostFrame.height * y)
            let hit = frameRootHit(point, host: host, frameView: frameView)
            let candidate = hitButton(hit, identifier: "documents.home", host: host)
            let matched = candidate != nil && candidate === button
            samplesMatch = samplesMatch && matched
            hitSamples.append([
                "point": ["x": point.x, "y": point.y],
                "hitViewClass": hit.map { String(reflecting: type(of: $0)) } ?? "",
                "buttonIdentifier": candidate?.accessibilityIdentifier() ?? "",
                "matchesCenterButton": matched
            ])
        }

        let styleMatches = window.styleMask.contains(WorkspaceWindowConfiguration.styleMask)
        let alive = host.window === window && content.window === window && frameView.window === window
        let nativeChrome = styleMatches && trafficLightsVisible &&
            window.titleVisibility == .hidden && window.titlebarAppearsTransparent &&
            !window.isMovableByWindowBackground
        let homeVisible = home.exposed && buttonExposure?.passed == true &&
            buttonContainsHome && homeClear && homeInLayout && homeInBar
        let homeHittable = homeVisible && hitInHost && buttonEnabled && button != nil && samplesMatch
        let checks: [String: Bool] = [
            "titled": window.styleMask.contains(.titled),
            "fullSizeContentView": window.styleMask.contains(.fullSizeContentView),
            "sharedWindowStyle": styleMatches,
            "nativeFrameRootAttached": alive,
            "nativeTitlebarPresent": true,
            "titleHidden": window.titleVisibility == .hidden,
            "titlebarTransparent": window.titlebarAppearsTransparent,
            "contentBackgroundDoesNotDragWindow": !window.isMovableByWindowBackground,
            "trafficLightsVisible": trafficLightsVisible,
            "homeAncestorsContainFullFrame": home.exposed,
            "homeButtonAncestorsContainFullFrame": buttonExposure?.passed == true,
            "homeButtonCoversNamedFrame": buttonContainsHome,
            "homeOutsideNativeTitlebar": homeClear,
            "homeInsideContentLayout": homeInLayout,
            "homeInsideDocumentBar": homeInBar,
            "documentBarAncestorsContainFullFrame": bar.exposed,
            "documentBarOutsideNativeTitlebar": barClear,
            "documentBarInsideContentLayout": barInLayout,
            "documentBarHeightMatches": barHeightMatches,
            "centerHitInsideHost": hitInHost,
            "hitButtonLineage": button != nil,
            "homeButtonEnabled": buttonEnabled,
            "homeHitSamplesMatch": samplesMatch
        ]
        var evidence: [String: Any] = [
            "kind": "Measured native titled-window Home geometry and frame-root hit test",
            "passed": checks.values.allSatisfy { $0 },
            "checks": checks, "nativeChrome": nativeChrome,
            "homeFullyVisible": homeVisible, "homeHittable": homeHittable, "windowAlive": alive,
            "coordinateSpace": "window-base AppKit coordinates; logical frames use host top-left",
            "homeFrame": frame(home.windowFrame), "homeLogicalFrame": frame(home.logicalFrame),
            "documentBarFrame": frame(bar.windowFrame), "documentBarLogicalFrame": frame(bar.logicalFrame),
            "documentBarHeight": Double(bar.logicalFrame.height),
            "expectedDocumentBarHeight": Double(WorkspaceWindowConfiguration.documentBarHeight),
            "nativeTitlebarFrame": frame(titlebar), "contentLayoutRect": frame(window.contentLayoutRect),
            "homeTitlebarIntersection": frame(homeIntersection),
            "documentBarTitlebarIntersection": frame(barIntersection),
            "reservedTopInset": Double(WorkspaceWindowConfiguration.reservedTopInset(in: window)),
            "geometryTolerancePoints": Double(geometryTolerance),
            "ancestorChecks": home.ancestorChecks, "documentBarAncestorChecks": bar.ancestorChecks,
            "buttonAncestorChecks": buttonExposure?.checks ?? [],
            "trafficLights": lights, "trafficLightsVisible": trafficLightsVisible,
            "nativeHitTest": true, "nativeHitTestRoot": "window.contentView.superview",
            "frameRootHitTest": true, "frameViewClass": String(reflecting: type(of: frameView)),
            "frameViewBounds": frame(frameView.convert(frameView.bounds, to: nil)),
            "hitViewClass": recipient.map { String(reflecting: type(of: $0)) } ?? "",
            "buttonIdentifier": button?.accessibilityIdentifier() ?? "",
            "hitButtonLineage": button != nil, "buttonEnabled": buttonEnabled,
            "homeHitSamples": hitSamples,
            "windowIdentity": String(describing: ObjectIdentifier(window)),
            "physicalInput": false, "windowVisible": window.isVisible
        ]
        evidence["buttonFrame"] = buttonWindowFrame.map { frame($0) as Any } ?? NSNull()
        evidence["hitViewIdentifier"] = recipient?.accessibilityIdentifier() ?? ""
        return evidence
    }

    static func requireNativeHome(_ evidence: [String: Any]) throws {
        guard let checks = evidence["checks"] as? [String: Bool],
              !checks.isEmpty, checks.values.allSatisfy({ $0 }) else {
            let failed = (evidence["checks"] as? [String: Bool] ?? [:])
                .filter { !$0.value }.keys.sorted().joined(separator: ", ")
            throw failure("Native Home exposure failed: " + failed +
                " [home=\(evidence["homeFrame"] ?? NSNull())," +
                " titlebar=\(evidence["nativeTitlebarFrame"] ?? NSNull())," +
                " bar=\(evidence["documentBarFrame"] ?? NSNull())," +
                " hit=\(evidence["hitViewClass"] ?? NSNull())," +
                " button=\(evidence["buttonIdentifier"] ?? NSNull())]")
        }
    }

    /// Mandatory capture gate shared with UISnapshot.swift. This observes the
    /// original window; it never changes its chrome, z-order, focus or Home state.
    static func nativeHomeEvidence(host: NSView, documents: WorkspaceDocuments,
                                   recorder: SnapshotGeometryRecorder) throws -> [String: Any] {
        if documents.isPresentationMode {
            let tabBarHidden = recorder.frames["documents.tabs"] == nil && recorder.frames["documents.home"] == nil
            guard tabBarHidden else {
                throw failure("Document tab bar leaked into presentation mode (\(documents.activeStore?.workspaceMode ?? "unknown"))")
            }
            return [
                "kind": "Presentation mode hides document tabs bar",
                "passed": true,
                "presentationMode": true,
                "documentBarHidden": true,
                "home": documents.isHome,
                "documentCount": documents.documents.count
            ]
        }
        var evidence = try inspectNativeHome(host: host, recorder: recorder)
        try requireNativeHome(evidence)
        evidence["home"] = documents.isHome
        evidence["documentCount"] = documents.documents.count
        return evidence
    }

    /// Exercise the actual control reached from the original native frame root.
    /// Named geometry only locates it; no controller route substitutes for a hit.
    static func clickControl(_ name: String, method: String, eventNumber: Int,
                                     host: NSView, recorder: SnapshotGeometryRecorder,
                                     releaseOutside: Bool,
                                     failureEvidence: inout [String: Any]?) throws -> [String: Any] {
        let window = try hiddenWindow(host: host, phase: "named control preflight")
        guard window.styleMask.contains(.titled), window.styleMask.contains(.fullSizeContentView),
              let content = window.contentView, let frameView = content.superview,
              frameView !== host, frameView.window === window,
              let titlebar = WorkspaceWindowConfiguration.nativeTitlebarFrame(in: window),
              finiteFrame(titlebar) else {
            throw failure("Named control replay requires the original native titled frame and titlebar")
        }
        let region = try namedRegion(name, host: host, frameView: frameView, recorder: recorder)
        let contentWindowBounds = content.convert(content.bounds, to: nil)
        guard region.exposed, containsFrame(contentWindowBounds, region.windowFrame) else {
            throw failure("Named control is clipped or covered by native chrome: " + name)
        }
        let point = CGPoint(x: region.hostFrame.midX, y: region.hostFrame.midY)
        guard let recipient = frameRootHit(point, host: host, frameView: frameView),
              recipient.window === window,
              recipient === host || recipient.isDescendant(of: host),
              !recipient.isHiddenOrHasHiddenAncestor else {
            throw failure("Full native frame did not hit an attached host control: " + name)
        }
        let identifier = controlIdentifier(name)
        let control = hitButton(recipient, identifier: identifier, host: host)
        let windowPoint = host.convert(point, to: nil)
        var evidence: [String: Any] = [
            "element": name, "method": method, "frame": frame(region.logicalFrame),
            "windowFrame": frame(region.windowFrame),
            "point": ["x": region.logicalFrame.midX, "y": region.logicalFrame.midY],
            "hitViewClass": String(reflecting: type(of: recipient)),
            "hitViewIdentity": String(describing: ObjectIdentifier(recipient)),
            "nativeHitTest": true, "nativeHitTestRoot": "window.contentView.superview",
            "frameRootHitTest": true, "fullyContained": region.exposed,
            "ancestorChecks": region.ancestorChecks,
            "nativeTitlebarFrame": frame(titlebar),
            "titlebarIntersection": frame(intersectionFrame(region.windowFrame, titlebar)),
            "hitButtonLineage": control != nil,
            "buttonIdentifier": control?.accessibilityIdentifier() ?? "",
            "physicalInput": false
        ]
        // Keep evidence even when Press, tracking, remember, or a later
        // assertion throws; failure must not erase the native hit recipient.
        defer { failureEvidence = evidence }
        evidence["windowNumber"] = window.windowNumber
        evidence["recipientMatchesButton"] = control.map { recipient === $0 } ?? false
        evidence["buttonEnabled"] = control?.isEnabled == true
        evidence["buttonWindowMatchesHost"] = control?.window === window
        if let control {
            evidence["buttonBounds"] = frame(control.bounds)
            evidence["buttonWindowFrame"] = frame(control.convert(control.bounds, to: nil))
            if let action = control.action { evidence["buttonAction"] = NSStringFromSelector(action) }
            if let target = control.target {
                evidence["buttonTargetClass"] = String(reflecting: type(of: target))
            }
        }
        if name.hasPrefix("documents.") || name.hasPrefix("gallery.card.") ||
            name.hasPrefix("inspector.tab.") || releaseOutside {
            guard let control, control.isEnabled else {
                throw failure("Named control did not hit its enabled native button: " + identifier +
                    " [hit=\(type(of: recipient)), id=\(recipient.accessibilityIdentifier())]")
            }
        }
        if name == "documents.home" {
            let measured = try inspectNativeHome(host: host, recorder: recorder)
            try requireNativeHome(measured)
            evidence["nativeHome"] = measured
        }
        evidence["releaseOutside"] = releaseOutside
        if method == "accessibility" {
            guard let control, control.isEnabled else {
                throw failure("Full native frame did not hit the enabled accessibility button: " + identifier +
                    " [hit=\(type(of: recipient)), id=\(recipient.accessibilityIdentifier())]")
            }
            evidence["accessibilityRole"] = control.accessibilityRole()?.rawValue ?? ""
            evidence["accessibilityIdentifier"] = control.accessibilityIdentifier()
            evidence["accessibilityLabel"] = control.accessibilityLabel() ?? ""
            evidence["accessibilityFrame"] = frame(control.accessibilityFrame())
            evidence["accessibilityLookup"] = "native-frame-hit-button-lineage"
            evidence["accessibilityMatchesHitView"] = recipient === control
            evidence["accessibilityMatchesHitLineage"] = true
            guard control.accessibilityPerformPress() else {
                throw failure("The actual accessibility button refused Press: " + identifier)
            }
            evidence["accessibilityPressed"] = true
            evidence["recipientAttachedAfterDelivery"] = recipient.window === window
            try hiddenWindow(host: host, phase: "after accessibility control press")
            return evidence
        }
        var releasePoint = windowPoint
        if releaseOutside, let control {
            releasePoint = control.convert(
                CGPoint(x: control.bounds.maxX + 8, y: control.bounds.midY), to: nil)
        }
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: windowPoint, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: eventNumber, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: releasePoint, modifierFlags: [],
            timestamp: timestamp + (releaseOutside ? 0.02 : 0.01), windowNumber: window.windowNumber, context: nil,
            eventNumber: eventNumber, clickCount: 1, pressure: 0) else {
            throw failure("Could not create the in-process control mouse events")
        }
        var drag: NSEvent?
        if releaseOutside {
            guard let event = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: releasePoint, modifierFlags: [],
                timestamp: timestamp + 0.01, windowNumber: window.windowNumber, context: nil,
                eventNumber: eventNumber, clickCount: 1, pressure: 1) else {
                throw failure("Could not create the native drag-out cancellation event")
            }
            drag = event
            evidence["dragEventWindowMatchesHost"] = event.window === window
        }
        evidence["downEventWindowMatchesHost"] = down.window === window
        evidence["upEventWindowMatchesHost"] = up.window === window
        evidence["eventWindowNumber"] = down.windowNumber
        evidence["eventLocationInWindow"] = ["x": windowPoint.x, "y": windowPoint.y]
        evidence["releaseEventLocationInWindow"] = ["x": releasePoint.x, "y": releasePoint.y]
        if let control {
            let local = control.convert(down.locationInWindow, from: nil)
            evidence["eventPointInButton"] = ["x": local.x, "y": local.y]
            evidence["eventPointInsideButton"] = control.bounds.contains(local)
            let released = control.convert(up.locationInWindow, from: nil)
            evidence["releasePointInButton"] = ["x": released.x, "y": released.y]
            evidence["releasePointInsideButton"] = control.bounds.contains(released)
            if releaseOutside, control.bounds.contains(released) {
                throw failure("Requested cancellation did not place mouse-up outside the native button")
            }
        }
        evidence["targetActionObservation"] = "Not instrumented; document-state effect is checked separately"
        if recipient is NativeEventSequenceControl {
            // This is the production control's ordinary responder lifecycle.
            // A never-ordered NSWindow has windowNumber -1, so the process event
            // queue cannot route its release. Bind the native event payload to
            // the actual hit window and deliver all phases to that hit recipient.
            let boundDown = SnapshotWindowMouseEvent(down, window: window)
            let boundUp = SnapshotWindowMouseEvent(up, window: window)
            evidence["downEventWindowMatchesHost"] = boundDown.window === window
            evidence["upEventWindowMatchesHost"] = boundUp.window === window
            evidence["nativeEventTransport"] = "separate responder calls; actual hit window bound to in-process NSEvent"
            recipient.mouseDown(with: boundDown)
            evidence["mouseDownDelivered"] = true
            if let drag {
                let boundDrag = SnapshotWindowMouseEvent(drag, window: window)
                recipient.mouseDragged(with: boundDrag)
                evidence["dragEventWindowMatchesHost"] = boundDrag.window === window
                evidence["mouseDraggedDelivered"] = true
                evidence["mouseDraggedDelivery"] = "direct"
            }
            recipient.mouseUp(with: boundUp)
            evidence["mouseUpDelivery"] = "direct"
            evidence["matchingReleaseStillQueued"] = false
            evidence["recipientAttachedAfterDelivery"] = recipient.window === window
            try hiddenWindow(host: host, phase: "after separate native mouse event delivery")
            return evidence
        }
        let app = NSApplication.shared
        // Native controls may synchronously track in mouseDown. Queue only the
        // matching release; never order the window with application sendEvent.
        app.postEvent(up, atStart: true)
        if let drag { app.postEvent(drag, atStart: true) }
        recipient.mouseDown(with: down)
        evidence["mouseDownDelivered"] = true
        if let drag {
            if let queued = app.nextEvent(matching: .leftMouseDragged, until: Date(),
                                          inMode: .eventTracking, dequeue: false),
               queued.eventNumber == eventNumber, queued.windowNumber == window.windowNumber {
                _ = app.nextEvent(matching: .leftMouseDragged, until: Date(),
                                  inMode: .eventTracking, dequeue: true)
                recipient.mouseDragged(with: drag)
                evidence["mouseDraggedDelivered"] = true
                evidence["mouseDraggedDelivery"] = "direct"
            } else {
                evidence["mouseDraggedDelivered"] = false
                evidence["mouseDraggedDelivery"] = "matching queued drag no longer pending"
            }
        }
        if let queued = app.nextEvent(matching: .leftMouseUp, until: Date(),
                                      inMode: .eventTracking, dequeue: false),
           queued.eventNumber == eventNumber, queued.windowNumber == window.windowNumber {
            _ = app.nextEvent(matching: .leftMouseUp, until: Date(),
                              inMode: .eventTracking, dequeue: true)
            recipient.mouseUp(with: up)
            evidence["mouseUpDelivery"] = "direct"
            evidence["matchingReleaseStillQueued"] = true
        } else {
            // Retain the legacy transport label, but do not infer that the
            // control sent its action merely because the queued up disappeared.
            evidence["mouseUpDelivery"] = "tracking-loop"
            evidence["matchingReleaseStillQueued"] = false
            evidence["mouseUpDeliveryEvidence"] = "Matching queued release no longer pending; action dispatch is not inferred"
        }
        evidence["recipientAttachedAfterDelivery"] = recipient.window === window
        try hiddenWindow(host: host, phase: "after named control mouse delivery")
        return evidence
    }

    static func nativeClickFailureContext(_ evidence: [String: Any], home: Bool,
                                                  documentCount: Int) -> String {
        let keys: Set<String> = [
            "element", "method", "frame", "windowFrame", "point", "nativeHitTestRoot",
            "hitViewClass", "buttonIdentifier", "hitButtonLineage", "buttonEnabled",
            "recipientMatchesButton", "buttonWindowMatchesHost", "buttonBounds",
            "buttonWindowFrame", "buttonAction", "buttonTargetClass", "windowNumber",
            "eventWindowNumber", "downEventWindowMatchesHost", "upEventWindowMatchesHost",
            "eventLocationInWindow", "eventPointInButton", "eventPointInsideButton",
            "releaseOutside", "releaseEventLocationInWindow", "releasePointInButton",
            "releasePointInsideButton", "dragEventWindowMatchesHost",
            "mouseDownDelivered", "mouseDraggedDelivered", "mouseDraggedDelivery",
            "mouseUpDelivery", "mouseUpDeliveryEvidence",
            "matchingReleaseStillQueued", "targetActionObservation", "accessibilityPressed",
            "recipientAttachedAfterDelivery", "documentCreationObserved",
            "cancellationObserved", "cancellationScope",
            "homeNavigationObserved", "documentsRetained", "hostWindowUnchanged",
            "windowWillCloseCount"
        ]
        var detail = evidence.filter { keys.contains($0.key) }
        detail["homeAfter"] = home
        detail["documentCountAfter"] = documentCount
        do {
            let data = try JSONSerialization.data(withJSONObject: detail, options: [.sortedKeys])
            return "\nNative click diagnostic: " + (String(data: data, encoding: .utf8) ?? "{}")
        } catch {
            return "\nNative click diagnostic serialization failed: " + error.localizedDescription
        }
    }

}

/// Window-bound in-process mouse payload for a native window that has never
/// been ordered. No global event is posted and no action/controller is invoked.
private final class SnapshotWindowMouseEvent: NSEvent {
    private let payload: NSEvent
    private weak var eventWindow: NSWindow?
    init(_ payload: NSEvent, window: NSWindow) {
        self.payload = payload
        eventWindow = window
        super.init()
    }
    required init?(coder: NSCoder) { return nil }
    override var window: NSWindow? { eventWindow }
    override var windowNumber: Int { payload.windowNumber }
    override var type: NSEvent.EventType { payload.type }
    override var locationInWindow: NSPoint { payload.locationInWindow }
    override var modifierFlags: NSEvent.ModifierFlags { payload.modifierFlags }
    override var timestamp: TimeInterval { payload.timestamp }
    override var eventNumber: Int { payload.eventNumber }
    override var clickCount: Int { payload.clickCount }
    override var buttonNumber: Int { payload.buttonNumber }
    override var pressure: Float { payload.pressure }
}
