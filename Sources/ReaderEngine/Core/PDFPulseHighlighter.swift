import SwiftUI
import AppKit
import PDFKit
import QuartzCore
import MarginCore

// MARK: - Bidirectional Source Jump Feedback

/// Reject invalid geometry before it reaches SwiftUI layout or Core Graphics.
/// Validate again after padding/conversion because finite components can overflow.
private enum ReaderPulseGeometry {
    static func validated(_ rect: CGRect) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite else { return nil }
        let normalized = rect.standardized
        guard !normalized.isEmpty,
              normalized.width > 0, normalized.height > 0,
              normalized.minX.isFinite, normalized.minY.isFinite,
              normalized.maxX.isFinite, normalized.maxY.isFinite else { return nil }
        return normalized
    }
}

/// Transient source-location feedback for EPUB, Markdown, image and SwiftUI readers.
/// The system chooses the animation cadence; reduced motion keeps a static marker.
public struct PDFPulseHighlighter: View {
    public let targetRect: CGRect
    public let colorIndex: Int
    public let pageLabel: String?
    public let triggerID: UUID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate: Date = Date()
    @State private var isVisible: Bool = true

    public init(
        targetRect: CGRect,
        colorIndex: Int = 7,
        pageLabel: String? = nil,
        triggerID: UUID = UUID()
    ) {
        self.targetRect = targetRect
        self.colorIndex = colorIndex
        self.pageLabel = pageLabel
        self.triggerID = triggerID
    }

    public var body: some View {
        GeometryReader { geometry in
            if isVisible,
               let target = ReaderPulseGeometry.validated(targetRect),
               let padded = ReaderPulseGeometry.validated(
                   target.insetBy(dx: -MarginTokens.Spacing.sm, dy: -MarginTokens.Spacing.xs)
               ),
               let viewport = ReaderPulseGeometry.validated(CGRect(origin: .zero, size: geometry.size)),
               padded.intersects(viewport) {
                TimelineView(.animation(minimumInterval: nil, paused: reduceMotion)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                    let progress = min(1.0, elapsed / 2.15)
                    let envelope = reduceMotion ? 1.0 : 1.0 - pow(progress, 2.2)
                    let breathing = reduceMotion ? 1.0 : 0.75 + 0.25 * cos(elapsed * 9.0)
                    let baseColor = MarginTokens.swatch(colorIndex).cardHeader.color

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                            .fill(baseColor.opacity(0.18 * envelope * breathing))
                            .frame(width: padded.width, height: padded.height)
                            .position(x: padded.midX, y: padded.midY)

                        RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                            .stroke(baseColor.opacity(0.9 * envelope), lineWidth: MarginTokens.Stroke.selection)
                            .frame(width: padded.width, height: padded.height)
                            .position(x: padded.midX, y: padded.midY)

                        if let pageLabel, !pageLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           viewport.width > 2 * MarginTokens.Spacing.sm,
                           viewport.height > 2 * MarginTokens.Spacing.lg {
                            let badgeWidth = min(280, viewport.width - 2 * MarginTokens.Spacing.sm)
                            let halfBadgeWidth = badgeWidth / 2
                            Text(pageLabel)
                                .font(MarginTokens.Typography.microNumeric)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(MarginTokens.onAccentForeground.color)
                                .padding(.horizontal, MarginTokens.Spacing.xs)
                                .padding(.vertical, MarginTokens.Spacing.xxs)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .fill(baseColor)
                                )
                                .frame(maxWidth: badgeWidth)
                                .opacity(envelope)
                                .position(
                                    x: min(
                                        viewport.maxX - MarginTokens.Spacing.sm - halfBadgeWidth,
                                        max(MarginTokens.Spacing.sm + halfBadgeWidth, padded.minX + MarginTokens.Spacing.section)
                                    ),
                                    y: min(
                                        viewport.maxY - MarginTokens.Spacing.lg,
                                        max(MarginTokens.Spacing.lg, padded.minY - MarginTokens.Spacing.lg)
                                    )
                                )
                        }
                    }
                }
            }
        }
        // Preserve the target's actual edges when it is partly outside the viewport.
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: triggerID) { @MainActor in
            guard !Task.isCancelled else { return }
            startDate = Date()
            isVisible = true
            do {
                try await Task.sleep(nanoseconds: 2_200_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            isVisible = false
        }
    }
}

/// Transparent, noninteractive PDF overlay that follows the captured source page
/// during scrolling and zooming. A document/page replacement ends the feedback.
@MainActor
public final class PDFPulseOverlayNSView: NSView {
    public weak var pdfView: PDFView? {
        didSet {
            if oldValue !== pdfView { stopPulse() }
        }
    }

    private weak var activeDocument: PDFDocument?
    private weak var activePage: PDFPage?
    private var activePageIndex: Int?
    private var activePDFRect: CGRect?
    private var activeColor: NSColor = MarginTokens.swatch(7).cardHeader.nsColor
    private var pulseStartTime: CFTimeInterval = 0
    private var displayTimer: Timer?
    private let pulseDuration: CFTimeInterval = 2.15

    public override var isFlipped: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopPulse()
        }
    }

    public func triggerPulse(
        pageIndex: Int,
        pdfRect: CGRect,
        colorIndex: Int = 7
    ) {
        // Even an invalid new request supersedes the old location.
        stopPulse()
        guard let rect = ReaderPulseGeometry.validated(pdfRect),
              let document = pdfView?.document,
              let page = pdfView?.readerPage(at: pageIndex, containing: rect) else { return }

        activeDocument = document
        activePage = page
        activePageIndex = pageIndex
        activePDFRect = rect
        activeColor = MarginTokens.swatch(colorIndex).cardHeader.nsColor
        pulseStartTime = CACurrentMediaTime()
        isHidden = false

        let reportedRate = window?.screen?.maximumFramesPerSecond ?? 60
        let framesPerSecond = min(120, reportedRate > 0 ? reportedRate : 60)
        let interval = 1.0 / Double(framesPerSecond)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            // This timer is registered only on the main run loop. Keeping the
            // callback synchronous avoids a queued actor task for every frame.
            MainActor.assumeIsolated {
                self.refreshPulse()
            }
        }
        timer.tolerance = interval * 0.1
        displayTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        needsDisplay = true
    }

    public func stopPulse() {
        displayTimer?.invalidate()
        displayTimer = nil
        activeDocument = nil
        activePage = nil
        activePageIndex = nil
        activePDFRect = nil
        isHidden = true
        needsDisplay = true
    }

    private var hasCurrentSource: Bool {
        guard let document = activeDocument,
              pdfView?.document === document,
              let pageIndex = activePageIndex,
              let page = activePage,
              page.document === document,
              pdfView?.readerPage(page, represents: pageIndex) == true else { return false }
        return true
    }

    private func refreshPulse() {
        let elapsed = CACurrentMediaTime() - pulseStartTime
        guard hasCurrentSource, elapsed >= 0, elapsed < pulseDuration else {
            stopPulse()
            return
        }
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hasCurrentSource,
              let pdfView,
              let page = activePage,
              let pdfRect = activePDFRect,
              let ctx = NSGraphicsContext.current?.cgContext else { return }

        let elapsed = CACurrentMediaTime() - pulseStartTime
        guard elapsed >= 0 && elapsed < pulseDuration else { return }

        let rectInPDFView = pdfView.convert(pdfRect, from: page)
        guard let converted = ReaderPulseGeometry.validated(convert(rectInPDFView, from: pdfView)),
              let viewRect = ReaderPulseGeometry.validated(
                  converted.insetBy(dx: -MarginTokens.Spacing.sm, dy: -MarginTokens.Spacing.xs)
              ),
              let viewport = ReaderPulseGeometry.validated(bounds),
              viewRect.intersects(viewport) else { return }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let progress = min(1.0, max(0.0, elapsed / pulseDuration))
        let envelope = reduceMotion ? CGFloat(1) : CGFloat(1.0 - pow(progress, 2.2))
        let breathing = reduceMotion ? CGFloat(1) : CGFloat(0.75 + 0.25 * cos(elapsed * 9.0))

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: viewport)
        let basePath = CGPath(
            roundedRect: viewRect,
            cornerWidth: MarginTokens.Radius.card,
            cornerHeight: MarginTokens.Radius.card,
            transform: nil
        )
        ctx.setFillColor(activeColor.withAlphaComponent(0.18 * envelope * breathing).cgColor)
        ctx.addPath(basePath)
        ctx.fillPath()
        ctx.setStrokeColor(activeColor.withAlphaComponent(0.9 * envelope).cgColor)
        ctx.setLineWidth(MarginTokens.Stroke.selection)
        ctx.addPath(basePath)
        ctx.strokePath()
    }
}
