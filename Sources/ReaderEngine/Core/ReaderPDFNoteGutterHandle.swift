import AppKit

/// The divider previews the new width while dragging. Its release commits one
/// global preference in PDF points and lets PDFKit reflow the affected pages once.
@MainActor
final class ReaderPDFNoteGutterHandle: NSView {
    var commit: ((Double) -> Void)?
    var syncGeometry: (() -> Void)?
    let slotIndex: Int
    private var paperWidth: CGFloat = 0
    private var scale: CGFloat = 1
    private var initial: (x: CGFloat, frame: NSRect)?
    private var preview: CGFloat?
    var isResizing: Bool { initial != nil }

    init(slotIndex: Int) {
        self.slotIndex = slotIndex
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("reader.extendedGutterDivider." + String(slotIndex))
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("扩展笔记页边宽度")
        toolTip = "拖动调整扩展笔记页边宽度，双击恢复自动宽度"
    }

    required init?(coder: NSCoder) { nil }

    func setGeometry(frame: CGRect, width: CGFloat, scale: CGFloat) {
        guard !isResizing else { return }
        if self.frame != frame { self.frame = frame }
        if paperWidth != width { setAccessibilityValue(Int(width.rounded())) }
        paperWidth = width
        self.scale = scale
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func draw(_ dirtyRect: NSRect) {
        (isResizing ? NSColor.controlAccentColor : NSColor.separatorColor).setFill()
        NSBezierPath(rect: CGRect(x: bounds.midX - 0.5, y: bounds.minY, width: 1, height: bounds.height)).fill()
    }

    override func mouseDown(with event: NSEvent) {
        syncGeometry?()
        if event.clickCount == 2 { commit?(0); return }
        initial = (event.locationInWindow.x, frame)
        preview = paperWidth
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let initial else { return }
        let delta = (event.locationInWindow.x - initial.x) / scale
        let newWidth = min(4096, max(96, paperWidth - delta))
        preview = newWidth
        frame = initial.frame.offsetBy(dx: (paperWidth - newWidth) * scale, dy: 0)
    }

    override func mouseUp(with event: NSEvent) {
        guard initial != nil else { return }
        mouseDragged(with: event)
        let width = preview ?? paperWidth
        initial = nil
        preview = nil
        needsDisplay = true
        if abs(width - paperWidth) >= 0.5 { commit?(width.rounded()) }
    }

    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if let initial { frame = initial.frame }
        initial = nil
        preview = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil); return }
        let increment = event.modifierFlags.contains(.shift) ? 24.0 : 8.0
        if event.keyCode == 123 { commit?(min(4096, paperWidth + increment)) }
        else if event.keyCode == 124 { commit?(max(96, paperWidth - increment)) }
        else { super.keyDown(with: event) }
    }
}
