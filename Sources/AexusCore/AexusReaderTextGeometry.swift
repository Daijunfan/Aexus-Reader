import Foundation

/// A position beside a source character, independent of viewport pagination.
/// Line-height offsets keep a rigid drawing attached to its source through reflow.
public struct ReaderTextAnchorPoint: Codable, Hashable, Sendable {
    public var utf16Offset: Int
    public var dxInLineHeights: Double
    public var dyInLineHeights: Double

    public init(utf16Offset: Int, dxInLineHeights: Double, dyInLineHeights: Double) {
        self.utf16Offset = utf16Offset
        self.dxInLineHeights = dxInLineHeights
        self.dyInLineHeights = dyInLineHeights
    }
}

/// Stored in the existing annotation/excerpt JSON payload, so normal persistence,
/// copying and undo retain geometry without a separate cache or database lookup.
/// Consumers validate schema, section and source text identity before projection.
public struct ReaderTextGeometryAnchor: Codable, Hashable, Sendable {
    public var schemaVersion: Int
    public var sectionIndex: Int
    public var utf16Length: Int
    public var sourceTextDigest: String
    public var points: [ReaderTextAnchorPoint]
    public var rectCorners: [[ReaderTextAnchorPoint]]

    public init(
        schemaVersion: Int = 1,
        sectionIndex: Int,
        utf16Length: Int,
        sourceTextDigest: String,
        points: [ReaderTextAnchorPoint],
        rectCorners: [[ReaderTextAnchorPoint]]
    ) {
        self.schemaVersion = schemaVersion
        self.sectionIndex = sectionIndex
        self.utf16Length = utf16Length
        self.sourceTextDigest = sourceTextDigest
        self.points = points
        self.rectCorners = rectCorners
    }
}
