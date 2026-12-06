import AppKit
import Combine
import SwiftUI
import MarginCore

/// Scratch work belongs to one mounted review session, never to source notes.
/// Eviction bounds retained strokes and undo history across previously seen cards.
@MainActor
final class ReviewScratchSession: ObservableObject {
    private var drafts: [String: ReviewScratchDraft] = [:]
    private var recency: [String] = []
    private let maximumDrafts = 24
    private let maximumRetainedPoints = 262_144

    fileprivate func draft(for cardID: String) -> ReviewScratchDraft {
        recency.removeAll { $0 == cardID }
        recency.append(cardID)
        if let existing = drafts[cardID] { return existing }
        let draft = ReviewScratchDraft()
        draft.onChange = { [weak self] in
            self?.trim(protecting: cardID)
        }
        drafts[cardID] = draft
        trim(protecting: cardID)
        return draft
    }

    func undoDrawing(for cardID: String) { drafts[cardID]?.undo() }
    func redoDrawing(for cardID: String) { drafts[cardID]?.redo() }

    func removeAll() {
        drafts.removeAll()
        recency.removeAll()
    }

    private func trim(protecting cardID: String) {
        while drafts.count > maximumDrafts ||
                drafts.values.reduce(0, { $0 + $1.retainedPointCount }) > maximumRetainedPoints {
            guard let oldest = recency.first(where: { $0 != cardID }) else { break }
            drafts.removeValue(forKey: oldest)
            recency.removeAll { $0 == oldest }
        }
    }
}

fileprivate struct ReviewScratchStroke {
    let id = UUID()
    var points: [CGPoint]
    var bounds: CGRect
}

@MainActor
fileprivate final class ReviewScratchDraft: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var drawingRevision: UInt64 = 0
    private(set) var strokes: [ReviewScratchStroke] = []
    private var undoStates: [[ReviewScratchStroke]] = []
    private var redoStates: [[ReviewScratchStroke]] = []
    var onChange: (() -> Void)?

    var canUndo: Bool { !undoStates.isEmpty }
    var canRedo: Bool { !redoStates.isEmpty }
    var retainedPointCount: Int {
        pointCount(strokes) +
            undoStates.reduce(0) { $0 + pointCount($1) } +
            redoStates.reduce(0) { $0 + pointCount($1) }
    }

    func setText(_ value: String) {
        let bounded = String(value.prefix(16_384))
        guard text != bounded else { return }
        text = bounded
        onChange?()
    }

    func replaceDrawing(with replacement: [ReviewScratchStroke]) {
        guard replacement.map(\.id) != strokes.map(\.id) else { return }
        undoStates.append(strokes)
        redoStates.removeAll()
        strokes = replacement
        var count = pointCount(strokes)
        while strokes.count > 128 || count > 65_536 {
            count -= strokes.removeFirst().points.count
        }
        didChangeDrawing()
    }

    func clearDrawing() { replaceDrawing(with: []) }

    func undo() {
        guard let previous = undoStates.popLast() else { return }
        redoStates.append(strokes)
        strokes = previous
        didChangeDrawing()
    }

    func redo() {
        guard let next = redoStates.popLast() else { return }
        undoStates.append(strokes)
        strokes = next
        didChangeDrawing()
    }

    private func didChangeDrawing() {
        if undoStates.count > 24 { undoStates.removeFirst(undoStates.count - 24) }
        if redoStates.count > 24 { redoStates.removeFirst(redoStates.count - 24) }
        // Count shared arrays conservatively so a long session cannot retain an
        // unbounded series of erased or cleared drawings through undo.
        while retainedPointCount > 131_072 {
            if !undoStates.isEmpty { undoStates.removeFirst() }
            else if !redoStates.isEmpty { redoStates.removeFirst() }
            else { break }
        }
        drawingRevision &+= 1
        onChange?()
    }

    private func pointCount(_ drawing: [ReviewScratchStroke]) -> Int {
        drawing.reduce(0) { $0 + $1.points.count }
    }
}

/// Pointer samples invalidate only the native canvas. Completed gestures and
/// typed text update this small overlay without publishing workspace mutations.
@MainActor
struct ReviewScratchPadView: View {
    let cardID: String
    let palette: MarginThemePalette
    @Binding var isPresented: Bool
    @ObservedObject private var draft: ReviewScratchDraft
    @State private var tool: ReviewScratchTool = .pen

    init(
        cardID: String,
        session: ReviewScratchSession,
        palette: MarginThemePalette,
        isPresented: Binding<Bool>
    ) {
        self.cardID = cardID
        self.palette = palette
        self._isPresented = isPresented
        self._draft = ObservedObject(wrappedValue: session.draft(for: cardID))
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ReviewScratchCanvas(draft: draft, tool: tool, ink: palette.primaryText.nsColor)
                .allowsHitTesting(tool != .typing)
                .opacity(tool == .typing ? 0.25 : 1)
                .accessibilityLabel("当前复习卡片的手写草稿")
                .accessibilityIdentifier("review.scratch.canvas")

            if tool == .typing {
                TextEditor(text: Binding(
                    get: { draft.text },
                    set: { draft.setText($0) }
                ))
                .font(.system(size: 15))
                .foregroundStyle(palette.primaryText.color)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(palette.cardElevatedBackground.color.opacity(0.94))
                .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control))
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 52)
                .accessibilityLabel("当前复习卡片的文字草稿")
                .accessibilityIdentifier("review.scratch.text")
            } else if !draft.text.isEmpty {
                Text(draft.text)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.primaryText.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 56)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("review.scratch.textPreview")
            }

            HStack(spacing: 3) {
                scratchButton("画笔", selected: tool == .pen) { tool = .pen } content: {
                    MarginMN4Icon(.renamePencil, size: 15)
                }
                .accessibilityIdentifier("review.scratch.pen")
                scratchButton("文字草稿", selected: tool == .typing) { tool = .typing } content: {
                    MarginMN4Icon(.textCursor, size: 15)
                }
                .accessibilityIdentifier("review.scratch.typing")
                scratchButton("橡皮", selected: tool == .eraser) { tool = .eraser } content: {
                    MarginMN4Icon(.eraser, size: 15)
                }
                .accessibilityIdentifier("review.scratch.eraser")
                scratchButton("撤销手写草稿", disabled: tool == .typing || !draft.canUndo) {
                    draft.undo()
                } content: {
                    MN4ReviewVectorGlyph(kind: .undoArc, size: 15, lineWidth: 1.5)
                }
                .accessibilityIdentifier("review.scratch.undo")
                scratchButton("重做手写草稿", disabled: tool == .typing || !draft.canRedo) {
                    draft.redo()
                } content: {
                    MN4ReviewVectorGlyph(kind: .undoArc, size: 15, lineWidth: 1.5)
                        .scaleEffect(x: -1, y: 1)
                }
                .accessibilityIdentifier("review.scratch.redo")
                Button {
                    draft.clearDrawing()
                } label: {
                    Text("清空手写")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .frame(minWidth: 44, minHeight: 26)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                .disabled(tool == .typing || draft.strokes.isEmpty)
                .help("清空当前卡片的手写草稿，可撤销")
                .accessibilityIdentifier("review.scratch.clear")
                scratchButton("关闭草稿") { isPresented = false } content: {
                    MarginMN4Icon(.closeCross, size: 12)
                }
                .accessibilityIdentifier("review.scratch.close")
            }
            .foregroundStyle(palette.primaryText.color)
            .padding(3)
            .background(palette.floatingBarBackground.color, in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            }
            .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
            .padding(MarginTokens.Spacing.sm)
        }
        .clipped()
    }

    private func scratchButton<Content: View>(
        _ title: String,
        selected: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            content()
                .foregroundStyle(selected ? palette.accent.color : palette.secondaryText.color)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette, isActive: selected), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private enum ReviewScratchTool: Equatable {
    case pen
    case eraser
    case typing
}

@MainActor
private struct ReviewScratchCanvas: NSViewRepresentable {
    let draft: ReviewScratchDraft
    let tool: ReviewScratchTool
    let ink: NSColor

    func makeNSView(context: Context) -> ReviewScratchNSView {
        let view = ReviewScratchNSView(frame: .zero)
        view.configure(draft: draft, tool: tool, ink: ink)
        return view
    }

    func updateNSView(_ view: ReviewScratchNSView, context: Context) {
        view.configure(draft: draft, tool: tool, ink: ink)
    }

    static func dismantleNSView(_ view: ReviewScratchNSView, coordinator: ()) {
        view.finishGesture(deferPublishing: true)
    }
}

@MainActor
private final class ReviewScratchNSView: NSView {
    private var draft: ReviewScratchDraft?
    private var strokes: [ReviewScratchStroke] = []
    private var currentPoints: [CGPoint] = []
    private var lastRevision: UInt64?
    private var isErasing = false
    private var tool: ReviewScratchTool = .pen
    private var ink = NSColor.labelColor

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    func configure(draft: ReviewScratchDraft, tool: ReviewScratchTool, ink: NSColor) {
        if self.draft !== draft || self.tool != tool {
            finishGesture(deferPublishing: true)
        }
        if self.draft !== draft || lastRevision != draft.drawingRevision {
            self.draft = draft
            lastRevision = draft.drawingRevision
            strokes = draft.strokes
            currentPoints.removeAll(keepingCapacity: true)
            isErasing = false
            needsDisplay = true
        }
        self.tool = tool
        if self.ink != ink {
            self.ink = ink
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard tool != .typing else { return }
        let point = normalizedPoint(for: event)
        if tool == .eraser {
            isErasing = true
            erase(near: point)
        } else {
            currentPoints = [point]
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard tool != .typing else { return }
        let point = normalizedPoint(for: event)
        if tool == .eraser {
            erase(near: point)
            return
        }
        if let previous = currentPoints.last {
            let a = viewPoint(previous)
            let b = viewPoint(point)
            guard hypot(a.x - b.x, a.y - b.y) >= 0.35 else { return }
            if currentPoints.count >= 2048 {
                currentPoints = currentPoints.enumerated().compactMap { index, point in
                    index.isMultiple(of: 2) ? point : nil
                }
                needsDisplay = true
            }
            currentPoints.append(point)
            setNeedsDisplay(CGRect(x: min(a.x, b.x) - 4, y: min(a.y, b.y) - 4,
                                   width: abs(a.x - b.x) + 8, height: abs(a.y - b.y) + 8))
        } else {
            currentPoints = [point]
        }
    }

    override func mouseUp(with event: NSEvent) {
        finishGesture()
    }

    func finishGesture(deferPublishing: Bool = false) {
        let hasPendingDrawing = !currentPoints.isEmpty || isErasing
        if !currentPoints.isEmpty {
            let points = currentPoints
            strokes.append(ReviewScratchStroke(points: points, bounds: normalizedBounds(points)))
            currentPoints.removeAll(keepingCapacity: true)
        }
        isErasing = false
        if hasPendingDrawing, let activeDraft = draft {
            // One eraser drag is one undo step, regardless of pointer sample count.
            let finishedDrawing = strokes
            if deferPublishing {
                // Representable updates/teardown cannot publish synchronously.
                // Capture the prior card, never whatever card is visible next.
                let revision = activeDraft.drawingRevision
                Task { @MainActor [weak activeDraft] in
                    guard let activeDraft, activeDraft.drawingRevision == revision else { return }
                    activeDraft.replaceDrawing(with: finishedDrawing)
                }
            } else {
                activeDraft.replaceDrawing(with: finishedDrawing)
            }
        }
        if !deferPublishing, let draft {
            lastRevision = draft.drawingRevision
            strokes = draft.strokes
        }
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        nextResponder?.magnify(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setStrokeColor(ink.cgColor)
        context.setFillColor(ink.cgColor)
        context.setLineWidth(2.1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setAllowsAntialiasing(true)

        for stroke in strokes {
            let rect = CGRect(x: stroke.bounds.minX * bounds.width, y: stroke.bounds.minY * bounds.height,
                              width: stroke.bounds.width * bounds.width, height: stroke.bounds.height * bounds.height)
            if rect.insetBy(dx: -4, dy: -4).intersects(dirtyRect) {
                draw(stroke.points, in: context)
            }
        }
        draw(currentPoints, in: context)
    }

    private func draw(_ points: [CGPoint], in context: CGContext) {
        guard let first = points.first else { return }
        if points.count == 1 {
            let point = viewPoint(first)
            context.fillEllipse(in: CGRect(x: point.x - 1.05, y: point.y - 1.05, width: 2.1, height: 2.1))
            return
        }
        context.beginPath()
        context.move(to: viewPoint(first))
        for point in points.dropFirst() { context.addLine(to: viewPoint(point)) }
        context.strokePath()
    }

    private func normalizedPoint(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(1, max(0, point.x / max(1, bounds.width))),
                       y: min(1, max(0, point.y / max(1, bounds.height))))
    }

    private func viewPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * bounds.width, y: point.y * bounds.height)
    }

    private func normalizedBounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func erase(near point: CGPoint) {
        let target = viewPoint(point)
        let previousCount = strokes.count
        strokes.removeAll { stroke in
            let area = CGRect(x: stroke.bounds.minX * bounds.width, y: stroke.bounds.minY * bounds.height,
                              width: stroke.bounds.width * bounds.width, height: stroke.bounds.height * bounds.height)
            guard area.insetBy(dx: -12, dy: -12).contains(target) else { return false }
            if stroke.points.count == 1, let first = stroke.points.first {
                let p = viewPoint(first)
                return hypot(target.x - p.x, target.y - p.y) <= 12
            }
            for (start, end) in zip(stroke.points, stroke.points.dropFirst()) {
                let a = viewPoint(start), b = viewPoint(end)
                let dx = b.x - a.x, dy = b.y - a.y
                let denominator = dx * dx + dy * dy
                let t = denominator > 0
                    ? min(1, max(0, ((target.x - a.x) * dx + (target.y - a.y) * dy) / denominator)) : 0
                if hypot(target.x - (a.x + t * dx), target.y - (a.y + t * dy)) <= 12 { return true }
            }
            return false
        }
        if strokes.count != previousCount { needsDisplay = true }
    }
}
