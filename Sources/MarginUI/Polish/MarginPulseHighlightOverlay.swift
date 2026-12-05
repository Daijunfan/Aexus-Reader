import SwiftUI
import AppKit
import MarginCore

// MARK: - 120Hz Bidirectional Source Jump Pulse Spotlight Overlay (`PDF <-> MindMap`)

/// Renders a 120Hz ProMotion gentle spotlight + inner breathing aura over a target `CGRect`
/// when jumping from a MindMap card, Outline row, Review card, OmniSearch hit, or `aexus-margin ui jump-pdf`.
public struct MarginPulseHighlightOverlay: View {
    public let targetRect: CGRect
    public let triggerID: UUID
    public let colorIndex: Int?
    public let palette: MarginThemePalette
    public var duration: TimeInterval
    public var cornerRadius: CGFloat
    public var onCompleted: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startTimestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    @State private var isActive: Bool = true
    @State private var completionTask: Task<Void, Never>? = nil

    public init(
        targetRect: CGRect,
        triggerID: UUID,
        colorIndex: Int? = nil,
        palette: MarginThemePalette,
        duration: TimeInterval = MarginMotion.pulseRingDuration,
        cornerRadius: CGFloat = MarginTokens.cardCornerRadius,
        onCompleted: (() -> Void)? = nil
    ) {
        self.targetRect = targetRect
        self.triggerID = triggerID
        self.colorIndex = colorIndex
        self.palette = palette
        self.duration = max(0.35, duration)
        self.cornerRadius = cornerRadius
        self.onCompleted = onCompleted
    }

    private var resolvedStrokeTint: MarginRGBA {
        guard let colorIndex else { return palette.accent }
        let safe = ((colorIndex % 16) + 16) % 16
        if safe == 12 && !palette.isDark {
            // Swatch 12 (Ivory White) uses theme accent in light/sepia/green paper so the locate ring stays crisp.
            return palette.accent
        }
        let swatch = MarginTokens.swatch(safe)
        return palette.isDark ? swatch.base : swatch.cardHeader
    }

    private var resolvedWashTint: MarginRGBA {
        guard let colorIndex else { return palette.accent }
        let safe = ((colorIndex % 16) + 16) % 16
        if safe == 12 && !palette.isDark {
            return palette.accent
        }
        let swatch = MarginTokens.swatch(safe)
        return swatch.base
    }

    public var body: some View {
        Group {
            if isActive && targetRect.width > 1 && targetRect.height > 1 {
                TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: !isActive)) { timeline in
                    let _ = timeline.date.timeIntervalSinceReferenceDate
                    let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startTimestamp)
                    let progress = min(1.0, elapsed / duration)

                    Canvas { context, _ in
                        drawPulseRings(context: &context, rect: targetRect, progress: progress)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .onAppear {
            restartPulse()
        }
        .onChange(of: triggerID) { _, _ in
            restartPulse()
        }
        .onDisappear {
            completionTask?.cancel()
            completionTask = nil
        }
    }

    private func restartPulse() {
        completionTask?.cancel()
        startTimestamp = ProcessInfo.processInfo.systemUptime
        isActive = true
        let currentTrigger = triggerID
        let waitNs = UInt64(duration * 1_000_000_000)
        completionTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: waitNs)
            } catch {
                return
            }
            guard !Task.isCancelled, self.triggerID == currentTrigger else { return }
            self.isActive = false
            self.onCompleted?()
        }
    }

    private func drawPulseRings(context: inout GraphicsContext, rect: CGRect, progress: Double) {
        // Smooth MarginNote 4 source-locate spotlight: cubic ease-out outer halo + warm highlight wash + crisp 1.5pt ring
        let clamped = min(1.0, max(0.0, progress))
        let easeOut = 1.0 - pow(1.0 - clamped, 3.0)
        let breath = sin(clamped * .pi)
        let settleFade = pow(max(0.0, 1.0 - clamped), 1.25)

        // 1. Soft outer expanding halo (omitted under Reduce Motion for calm static focus)
        if !reduceMotion {
            let outerSpread = CGFloat(2.5 + easeOut * 6.5)
            let outerRect = rect.insetBy(dx: -outerSpread, dy: -outerSpread * 0.82)
            let outerPath = Path(roundedRect: outerRect, cornerRadius: cornerRadius + 3.5, style: .continuous)
            context.stroke(
                outerPath,
                with: .color(resolvedStrokeTint.withOpacity((palette.isDark ? 0.34 : 0.28) * (1.0 - easeOut)).color),
                lineWidth: 1.25
            )
        }

        // 2. Gentle inner paper spotlight wash
        let innerRect = rect.insetBy(dx: -2.0, dy: -1.5)
        let innerPath = Path(roundedRect: innerRect, cornerRadius: cornerRadius + 1.0, style: .continuous)
        let washAlpha = (palette.isDark ? 0.20 : 0.24) * max(breath * 0.90, settleFade * 0.55)
        context.fill(
            innerPath,
            with: .color(resolvedWashTint.withOpacity(washAlpha).color)
        )

        // 3. Crisp primary locate frame (1.5pt optical stroke)
        let borderRect = rect.insetBy(dx: -2.0, dy: -1.5)
        let borderPath = Path(roundedRect: borderRect, cornerRadius: cornerRadius + 1.0, style: .continuous)
        context.stroke(
            borderPath,
            with: .color(resolvedStrokeTint.withOpacity(0.84 * settleFade).color),
            lineWidth: 1.50
        )
    }
}

// MARK: - MindMap Card Focus Halo Modifier

public struct MarginNodePulseHaloModifier: ViewModifier {
    public let isFocused: Bool
    public let pulseTrigger: UUID
    public let colorIndex: Int
    public let palette: MarginThemePalette
    public let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var haloScale: CGFloat = 1.0
    @State private var haloOpacity: Double = 0.0

    public init(
        isFocused: Bool,
        pulseTrigger: UUID,
        colorIndex: Int,
        palette: MarginThemePalette,
        cornerRadius: CGFloat = MarginTokens.cardCornerRadius
    ) {
        self.isFocused = isFocused
        self.pulseTrigger = pulseTrigger
        self.colorIndex = colorIndex
        self.palette = palette
        self.cornerRadius = cornerRadius
    }

    private var resolvedRingColor: Color {
        let safe = ((colorIndex % 16) + 16) % 16
        if safe == 12 && !palette.isDark {
            return palette.accent.color
        }
        let swatch = MarginTokens.swatch(safe)
        return (palette.isDark ? swatch.base : swatch.cardHeader).color
    }

    public func body(content: Content) -> some View {
        content
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius + 2.0, style: .continuous)
                    .stroke(resolvedRingColor, lineWidth: 1.50)
                    .scaleEffect(haloScale)
                    .opacity(haloOpacity)
                    .allowsHitTesting(false)
            )
            .onChange(of: pulseTrigger) { _, _ in
                guard isFocused else { return }
                triggerHaloAnimation()
            }
    }

    private func triggerHaloAnimation() {
        haloScale = reduceMotion ? 1.0 : 0.995
        haloOpacity = 0.86
        withAnimation(MarginMotion.resolve(MarginTokens.Motion.nodePulseHalo, reduceMotion: reduceMotion)) {
            haloScale = reduceMotion ? 1.0 : 1.035
            haloOpacity = 0.0
        }
    }
}

public extension View {
    func marginNodePulseHalo(
        isFocused: Bool,
        pulseTrigger: UUID,
        colorIndex: Int,
        palette: MarginThemePalette,
        cornerRadius: CGFloat = MarginTokens.cardCornerRadius
    ) -> some View {
        modifier(
            MarginNodePulseHaloModifier(
                isFocused: isFocused,
                pulseTrigger: pulseTrigger,
                colorIndex: colorIndex,
                palette: palette,
                cornerRadius: cornerRadius
            )
        )
    }
}
