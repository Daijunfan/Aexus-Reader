import Foundation

/// A renderer-provided view location. PDF x/y use native page coordinates; EPUB y is
/// a section fraction. Values are transient and never cause a per-scroll database write.
public enum ReaderViewportNavigationCommand: Equatable, Sendable {
    case step(Int)
    case seek(Double)
    /// Positive values move down in the mounted native viewport, in points.
    case scroll(Double)
}

public struct ReaderViewportAnchor: Codable, Equatable, Sendable {
    public let kind: String
    public let x: Double
    public let y: Double
    public let zoom: Double

    public init(kind: String, x: Double = 0, y: Double, zoom: Double = 1) {
        self.kind = kind
        self.x = x.isFinite ? x : 0
        let finiteY = y.isFinite ? y : 0
        self.y = kind == "epub" ? min(1, max(0, finiteY)) : finiteY
        self.zoom = zoom.isFinite ? min(5, max(0.25, zoom)) : 1
    }
}

public struct ReaderHistoryEntry: Codable, Equatable, Sendable {
    public let documentID: String
    public let pageIndex: Int
    public let viewportAnchor: ReaderViewportAnchor?

    public init(documentID: String, pageIndex: Int, viewportAnchor: ReaderViewportAnchor? = nil) {
        self.documentID = documentID
        self.pageIndex = max(0, pageIndex)
        self.viewportAnchor = viewportAnchor
    }
}
