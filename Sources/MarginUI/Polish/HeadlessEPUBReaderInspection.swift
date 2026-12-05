import AppKit
import MarginCore
import ReaderEngine

public struct HeadlessEPUBTextPaneState: Codable, Equatable, Sendable {
    public let identifier: String
    public let characters: Int
    public let startUTF16: Int
    public let endUTF16: Int
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
}

public struct HeadlessEPUBViewState: Codable, Equatable, Sendable {
    public let documentID: String
    public let sectionIndex: Int?
    public let sectionCount: Int?
    public let viewportPageIndex: Int?
    public let viewportPageCount: Int?
    public let bookProgress: Double?
    public let textPanes: [HeadlessEPUBTextPaneState]
}

@MainActor
enum HeadlessEPUBReaderInspection {
    static func capture(in root: NSView, documentID: String) -> HeadlessEPUBViewState {
        var panes: [HeadlessEPUBTextPaneState] = []
        func visit(_ view: NSView) {
            if let text = view as? NSTextView,
               (view.identifier?.rawValue.hasPrefix("reader.epub.") == true
                    || (text as? MarginReaderSelectableTextView)?.readerDocumentID == documentID),
               !view.isHiddenOrHasHiddenAncestor, !text.string.isEmpty {
                // A page NSTextView may report its enclosing clip's visibleRect;
                // intersect with its own bounds before measuring the actual pane.
                let visible = view.visibleRect.intersection(view.bounds)
                let frame = view.convert(visible, to: root).intersection(root.bounds)
                if frame.width > 20, frame.height > 20,
                   let manager = text.layoutManager, let container = text.textContainer {
                    let local = visible.offsetBy(dx: -text.textContainerOrigin.x, dy: -text.textContainerOrigin.y)
                    let glyphs = manager.glyphRange(forBoundingRect: local, in: container)
                    let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                    guard characters.length > 0 else { return }
                    panes.append(HeadlessEPUBTextPaneState(
                        identifier: view.identifier?.rawValue ?? "reader.epub.text",
                        characters: characters.length,
                        startUTF16: characters.location, endUTF16: NSMaxRange(characters),
                        x: Double(frame.minX), y: Double(frame.minY),
                        width: Double(frame.width), height: Double(frame.height)
                    ))
                }
            }
            for child in view.subviews { visit(child) }
        }
        visit(root)
        let location = EPUBReaderNavigationCenter.shared.locations[documentID]
        return HeadlessEPUBViewState(
            documentID: documentID, sectionIndex: location?.sectionIndex,
            sectionCount: location?.sectionCount, viewportPageIndex: location?.viewportPageIndex,
            viewportPageCount: location?.viewportPageCount, bookProgress: location?.bookProgress,
            textPanes: panes
        )
    }

    static func pixelIssues(scene: HeadlessSnapshotScene, state: HeadlessEPUBViewState,
                            bitmap: NSBitmapImageRep, pointSize: CGSize) -> [String] {
        guard scene.isImmersiveReaderScene, let pane = state.textPanes.first else { return [] }
        // Avoid the floating capsules and edge locator. Layout alone cannot prove
        // that an offscreen capture contains the loaded native text.
        let rect = CGRect(x: pane.x, y: pane.y, width: pane.width, height: pane.height)
            .insetBy(dx: pane.width * 0.20, dy: pane.height * 0.22)
        let sx = Double(bitmap.pixelsWide) / max(1, pointSize.width)
        let sy = Double(bitmap.pixelsHigh) / max(1, pointSize.height)
        var minimum = 1.0, maximum = 0.0, alpha = 0.0
        var samples = 0
        for y in stride(from: Int(rect.minY * sy), to: Int(rect.maxY * sy), by: 5) {
            for x in stride(from: Int(rect.minX * sx), to: Int(rect.maxX * sx), by: 5) {
                guard x >= 0, y >= 0, x < bitmap.pixelsWide, y < bitmap.pixelsHigh,
                      let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let light = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                minimum = min(minimum, light); maximum = max(maximum, light)
                alpha += color.alphaComponent
                samples += 1
            }
        }
        guard samples > 100 else { return ["native_epub_pixel_region_missing"] }
        var issues: [String] = []
        if alpha / Double(samples) < 0.95 { issues.append("native_epub_body_pixels_transparent") }
        if maximum - minimum < 0.15 { issues.append("native_epub_body_pixels_blank") }
        return issues
    }

    static func issues(scene: HeadlessSnapshotScene, state: HeadlessEPUBViewState) -> [String] {
        var issues: [String] = []
        if state.textPanes.isEmpty { issues.append("native_epub_text_missing") }
        if (state.sectionCount ?? 0) < 1 { issues.append("native_epub_location_missing") }
        if (state.viewportPageCount ?? 0) < 1 { issues.append("native_epub_pagination_missing") }
        if scene == .documentReaderEPUBTwoPage {
            let panes = state.textPanes.sorted { $0.x < $1.x }
            let expected = min(2, max(1, (state.viewportPageCount ?? 0) - (state.viewportPageIndex ?? 0)))
            if panes.count < expected || (expected == 2 &&
                (panes[1].x <= panes[0].x + panes[0].width * 0.8 || panes[1].startUTF16 < panes[0].endUTF16)) {
                issues.append("native_epub_two_page_layout_missing")
            }
        }
        return issues
    }
}
