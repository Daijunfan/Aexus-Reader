import Foundation
import MindMapCore

/// Shared camera intent for menus, workspace controls and Zen. A hosted canvas
/// consumes the request synchronously so repeated keys advance from its logical
/// destination while `MindStore.zoom` continues to report the displayed scale.
public enum CanvasZoom {
    public enum Command: Sendable {
        case zoomIn
        case zoomOut
        case actualSize
        case fit
        case scale(Double)
        /// Direct manipulation follows the slider without retargeting an ease.
        case scrub(Double)
    }

    public static let minimumScale: Double = 0.002
    public static let maximumScale: Double = 4
    /// Presets and keyboard steps share the full camera range. Large maps can
    /// remain below 25% after fitting, so zoom-out must still have a destination.
    public static let stops: [Double] = [
        minimumScale, 0.005, 0.01, 0.02, 0.05, 0.1,
        0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, maximumScale
    ]
    static let requestNotification = Notification.Name("AexusMindMapCanvasZoomRequest")

    /// Every input route retains the scale range needed for very large maps.
    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(maximumScale, max(minimumScale, value))
    }

    /// Discrete user commands clamp at the first/last stop, including after a
    /// continuous gesture leaves the camera between stops.
    public static func scale(after current: Double, direction: Int) -> Double {
        let value = clamped(current)
        if direction > 0 {
            return stops.first { $0 > value + 0.000_001 } ?? maximumScale
        }
        if direction < 0 {
            return stops.last { $0 < value - 0.000_001 } ?? min(value, stops[0])
        }
        return value
    }

    @MainActor public static func perform(_ command: Command, in store: MindStore) {
        let request = CanvasZoomRequest(command: command, store: store)
        NotificationCenter.default.post(name: requestNotification, object: request)
        guard !request.handled else { return }
        // A scene may not have created its native canvas yet. Retain the same
        // observable-store contract while the destination host is being created.
        switch command {
        case .zoomIn: store.zoom = scale(after: store.zoom, direction: 1)
        case .zoomOut: store.zoom = scale(after: store.zoom, direction: -1)
        case .actualSize: store.zoom = 1
        case .scale(let value), .scrub(let value):
            guard value.isFinite else { return }
            store.zoom = clamped(value)
        case .fit:
            store.focusID = nil
            store.fitRequest += 1
        }
    }
}

/// Internal acknowledgement prevents two canvases observing one workbook from
/// executing the same user command. Delivery and acknowledgement stay on main.
@MainActor final class CanvasZoomRequest: NSObject {
    let command: CanvasZoom.Command
    let store: MindStore
    var handled = false

    init(command: CanvasZoom.Command, store: MindStore) {
        self.command = command
        self.store = store
        super.init()
    }
}
