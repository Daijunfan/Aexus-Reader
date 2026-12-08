import AppKit
import SwiftUI

@MainActor
final class ReaderProgressSliderContainerNSView: NSView {
    let slider = ReaderProgressSliderNSView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        slider.frame = bounds
        slider.autoresizingMask = [.width, .height]
        addSubview(slider)
        if NSApplication.shared.activationPolicy() == .prohibited {
            let mirror = ReaderNativeProgressMirrorNSView(frame: bounds)
            mirror.source = slider
            mirror.autoresizingMask = [.width, .height]
            // Only the snapshot engine's post-PDF compositing pass calls draw
            // explicitly. Hide the passive layer during the ordinary view capture
            // so the live slider is never painted twice (including EPUB snapshots).
            mirror.wantsLayer = true
            mirror.layer?.isHidden = true
            addSubview(mirror)
        }
    }

    required init?(coder: NSCoder) { nil }
}

/// Renders the actual native cell state at Retina scale, never a substitute shape
/// or invented rectangle. The snapshot compositor discovers this passive leaf.
@MainActor
final class ReaderNativeProgressMirrorNSView: NSView {
    weak var source: ReaderProgressSliderNSView?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard NSApplication.shared.activationPolicy() == .prohibited,
              !(window?.isVisible ?? false), let source,
              source.bounds.width > 1, source.bounds.height > 1,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let scale: CGFloat = 2
        let width = max(1, Int(ceil(source.bounds.width * scale)))
        let height = max(1, Int(ceil(source.bounds.height * scale)))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { return }
        if let bytes = bitmap.bitmapData { memset(bytes, 0, bitmap.bytesPerRow * bitmap.pixelsHigh) }
        bitmap.size = source.bounds.size
        source.cacheDisplay(in: source.bounds, to: bitmap)
        guard let image = bitmap.cgImage else { return }
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.restoreGState()
    }
}

@MainActor
struct ReaderProgressRegionMarker: NSViewRepresentable {
    let identifier: String
    func makeNSView(context: Context) -> NSView {
        let view = ReaderProgressPassiveRegionNSView(frame: .zero)
        identify(view)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { identify(view) }
    private func identify(_ view: NSView) {
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityElement(false)
    }
}

private final class ReaderProgressPassiveRegionNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
