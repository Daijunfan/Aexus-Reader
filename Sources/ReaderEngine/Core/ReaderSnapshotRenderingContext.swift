import AppKit

/// Transient inputs shared by independently hosted Reader views during offscreen capture.
@MainActor
public enum ReaderSnapshotRenderingContext {
    private static var scopedPenBoxDock: ReaderPenBoxDockEdge? = nil

    /// The capture must keep this synchronous scope around view creation, layout and readback.
    /// Nested scopes and throwing captures restore the preceding value without touching defaults.
    public static func withPenBoxDock<Result>(
        _ dock: ReaderPenBoxDockEdge?,
        perform body: () throws -> Result
    ) rethrows -> Result {
        let previous = scopedPenBoxDock
        scopedPenBoxDock = dock
        defer { scopedPenBoxDock = previous }
        return try body()
    }

    static var penBoxDockOverride: ReaderPenBoxDockEdge? {
        // Inspect the existing app only; normal live views always keep their saved preference.
        guard NSApp?.activationPolicy() == .prohibited else { return nil }
        return scopedPenBoxDock
    }
}
