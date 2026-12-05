import AppKit
import SwiftUI
import MarginCore

/// A passive native measurement view. Selection anchors are document-local;
/// cursor telemetry needs the actual floating bar converted into screen points.
@MainActor
struct ReaderLivePaletteGeometryMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> PaletteGeometryView { PaletteGeometryView() }
    func updateNSView(_ view: PaletteGeometryView, context: Context) { view.publishFrame() }

    final class PaletteGeometryView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(publishFrame), name: name, object: window)
                }
            }
            publishFrame()
        }
        override func layout() { super.layout(); publishFrame() }
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); publishFrame() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); publishFrame() }
        @objc func publishFrame() {
            guard let window, bounds.width > 1, bounds.height > 1, !isHiddenOrHasHiddenAncestor else { return }
            let frame = window.convertToScreen(convert(bounds, to: nil))
            MarginLiveTelemetryBridge.shared.updateFloatingPalette(visible: true, screenFrame: frame)
        }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
