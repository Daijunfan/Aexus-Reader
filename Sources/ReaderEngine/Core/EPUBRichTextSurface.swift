import AppKit
import Foundation
import CryptoKit
import MarginCore

extension Notification.Name {
    static let readerRichTextSurfacesDidChange = Notification.Name("AexusReaderRichTextSurfacesDidChange")
}

/// A source coordinate survives pagination; offsets retain the position beside its glyph.
/// The owning document/section and source revision accompany persisted annotations.
struct EPUBRichTextSourceAnchor: Codable, Equatable, Sendable {
    let characterOffset: Int
    let horizontalOffset: Double
    let verticalOffset: Double
}

/// One visible native text container. A spread exposes at most two values and one scroll host.
/// chapterFrame is an unrolled chapter plane: page turns never reuse another page's coordinates.
/// Persist sourceAnchor as well when a mark must survive changed typography/reflow.
@MainActor
struct EPUBRichTextSurface {
    let textView: NSTextView
    let documentID: String
    var sourceIdentity: String = ""
    var utf16Length: Int = 0
    var sourceTextDigest: String = ""
    let sectionIndex: Int
    let sourceRange: NSRange
    let pageOrdinal: Int
    let layoutRevision: UUID
    let chapterSize: CGSize
    let chapterFrame: CGRect

    func chapterPoint(from point: CGPoint, in view: NSView) -> CGPoint {
        let local = textView.convert(point, from: view)
        return CGPoint(x: chapterFrame.minX + local.x - textView.bounds.minX,
                       y: chapterFrame.minY + local.y - textView.bounds.minY)
    }

    func viewPoint(fromChapter point: CGPoint, in view: NSView) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite, chapterFrame.contains(point) else { return nil }
        let local = CGPoint(x: point.x - chapterFrame.minX + textView.bounds.minX,
                            y: point.y - chapterFrame.minY + textView.bounds.minY)
        return view.convert(local, from: textView)
    }

    func chapterRect(from rect: CGRect, in view: NSView) -> CGRect {
        let local = textView.convert(rect, from: view).intersection(textView.bounds)
        guard !local.isNull, !local.isEmpty else { return .null }
        return local.offsetBy(dx: chapterFrame.minX - textView.bounds.minX,
                              dy: chapterFrame.minY - textView.bounds.minY)
    }

    func viewRect(fromChapter rect: CGRect, in view: NSView) -> CGRect? {
        let clipped = rect.intersection(chapterFrame)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return view.convert(clipped.offsetBy(dx: textView.bounds.minX - chapterFrame.minX,
                                             dy: textView.bounds.minY - chapterFrame.minY), from: textView)
    }

    func sourceAnchor(at point: CGPoint, in view: NSView) -> EPUBRichTextSourceAnchor? {
        guard sourceRange.location != NSNotFound, sourceRange.length > 0,
              let manager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, storage.length > 0 else { return nil }
        manager.ensureLayout(for: container)
        let local = textView.convert(point, from: view)
        let origin = textView.textContainerOrigin
        let contentPoint = CGPoint(x: local.x - origin.x, y: local.y - origin.y)
        let nearest = manager.characterIndex(for: contentPoint, in: container,
                                             fractionOfDistanceBetweenInsertionPoints: nil)
        let character = min(min(storage.length, NSMaxRange(sourceRange)) - 1,
                            max(sourceRange.location, nearest))
        guard character >= 0 else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: character)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let unit = max(1, line.height)
        return EPUBRichTextSourceAnchor(characterOffset: character,
            horizontalOffset: Double((contentPoint.x - glyphRect.minX) / unit),
            verticalOffset: Double((contentPoint.y - line.minY) / unit))
    }

    func viewPoint(for anchor: EPUBRichTextSourceAnchor, in view: NSView) -> CGPoint? {
        guard anchor.characterOffset >= 0, NSLocationInRange(anchor.characterOffset, sourceRange),
              anchor.horizontalOffset.isFinite, anchor.verticalOffset.isFinite,
              let manager = textView.layoutManager, let container = textView.textContainer,
              anchor.characterOffset < (textView.textStorage?.length ?? 0) else { return nil }
        manager.ensureLayout(for: container)
        let glyph = manager.glyphIndexForCharacter(at: anchor.characterOffset)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let unit = max(1, line.height)
        let origin = textView.textContainerOrigin
        return view.convert(CGPoint(x: origin.x + glyphRect.minX + CGFloat(anchor.horizontalOffset) * unit,
                                    y: origin.y + line.minY + CGFloat(anchor.verticalOffset) * unit), from: textView)
    }
    func projectedRect(for geometry: ReaderTextGeometryAnchor, in view: NSView) -> CGRect? {
        guard EPUBGeometryJumpTarget.range(for: geometry, sectionIndex: sectionIndex,
                                           utf16Length: utf16Length, sourceTextDigest: sourceTextDigest) != nil else { return nil }
        let anchors = geometry.rectCorners.flatMap { $0 } + geometry.points
        let projected = anchors.compactMap { point in
            viewPoint(for: EPUBRichTextSourceAnchor(characterOffset: point.utf16Offset,
                horizontalOffset: point.dxInLineHeights, verticalOffset: point.dyInLineHeights), in: view)
        }
        guard !projected.isEmpty else { return nil }
        let xs = projected.map(\.x), ys = projected.map(\.y)
        let rect = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0,
                          width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
        return rect.width > 1 && rect.height > 1 ? rect : rect.insetBy(dx: -6, dy: -6)
    }

}

/// Computed on source installation, never during annotation drawing or hit testing.
struct EPUBRichTextSourceFingerprint {
    let utf16Length: Int
    let digest: String

    init(plainText: String) {
        utf16Length = (plainText as NSString).length
        digest = SHA256.hash(data: Data(plainText.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct EPUBRenderedTextIdentity: Equatable {
    let documentID: String
    let sectionIndex: Int
    let utf16Length: Int
    let sourceTextDigest: String
}

/// Shared by production jump routing and native tests; geometry never falls back to a stale offset.
enum EPUBGeometryJumpTarget {
    static func range(for geometry: ReaderTextGeometryAnchor, sectionIndex: Int,
                      utf16Length: Int, sourceTextDigest: String) -> NSRange? {
        guard geometry.schemaVersion == 1, geometry.sectionIndex == sectionIndex,
              utf16Length > 0, geometry.utf16Length == utf16Length,
              !sourceTextDigest.isEmpty, geometry.sourceTextDigest == sourceTextDigest,
              let point = geometry.points.first ?? geometry.rectCorners.first?.first,
              point.utf16Offset >= 0, point.utf16Offset < utf16Length,
              point.dxInLineHeights.isFinite, point.dyInLineHeights.isFinite else { return nil }
        return NSRange(location: point.utf16Offset, length: 1)
    }
}
