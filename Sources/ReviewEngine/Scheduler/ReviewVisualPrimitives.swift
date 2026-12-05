import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

// MARK: - MarginNote 4 native review glyphs with vector fallback

enum MN4ReviewGlyphKind: Sendable {
    case flipCard          // `flip50@2x.png`
    case reviewQueue       // `reviewmenu@2x.png`
    case addReviewCard     // `reviewadd@2x.png`
    case speakerWave       // TTS read-aloud line glyph
    case deferClock        // Defer to tomorrow clock glyph
    case undoArc           // Undo curvature arrow
    case starFilled        // Filled bookmark star
    case splitDualDrawer   // Dual context pane glyph
    case barChart          // Analytics mini glyph
}

struct MN4ReviewVectorGlyph: View {
    let kind: MN4ReviewGlyphKind
    var size: CGFloat = 17.0
    var lineWidth: CGFloat = 1.60

    private var nativeAssetName: String? {
        switch kind {
        case .flipCard: return "flip50"
        case .reviewQueue: return "reviewmenu"
        case .addReviewCard: return "reviewadd"
        case .speakerWave: return "speaker"
        case .undoArc: return "undo2"
        case .starFilled: return "star"
        case .deferClock, .splitDualDrawer, .barChart: return nil
        }
    }

    @ViewBuilder
    var body: some View {
        if let name = nativeAssetName, let image = MarginMN4NativeAssets.image(named: name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            vectorFallback
        }
    }

    private var vectorFallback: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            switch kind {
            case .flipCard:
                // Original flip50@2x: square frame with opposing horizontal arrows.
                let card = CGRect(x: w * 0.09, y: h * 0.09, width: w * 0.82, height: h * 0.82)
                ctx.stroke(Path(roundedRect: card, cornerRadius: 0.6), with: .foreground, style: stroke)
                var arrows = Path()
                arrows.move(to: CGPoint(x: w * 0.41, y: h * 0.37))
                arrows.addLine(to: CGPoint(x: w * 0.77, y: h * 0.37))
                arrows.move(to: CGPoint(x: w * 0.64, y: h * 0.25))
                arrows.addLine(to: CGPoint(x: w * 0.77, y: h * 0.37))
                arrows.addLine(to: CGPoint(x: w * 0.64, y: h * 0.49))
                arrows.move(to: CGPoint(x: w * 0.59, y: h * 0.63))
                arrows.addLine(to: CGPoint(x: w * 0.23, y: h * 0.63))
                arrows.move(to: CGPoint(x: w * 0.36, y: h * 0.51))
                arrows.addLine(to: CGPoint(x: w * 0.23, y: h * 0.63))
                arrows.addLine(to: CGPoint(x: w * 0.36, y: h * 0.75))
                ctx.stroke(arrows, with: .foreground, style: stroke)

            case .reviewQueue:
                // Authentic `reviewmenu@2x.png`: 3 crisp circular bullets + 3 horizontal lines
                var lines = Path()
                for fy in [0.26, 0.50, 0.74] {
                    let dotR: CGFloat = 1.35
                    let dotRect = CGRect(x: w * 0.17 - dotR, y: h * fy - dotR, width: dotR * 2, height: dotR * 2)
                    ctx.fill(Path(ellipseIn: dotRect), with: .foreground)
                    lines.move(to: CGPoint(x: w * 0.34, y: h * fy))
                    lines.addLine(to: CGPoint(x: w * 0.86, y: h * fy))
                }
                ctx.stroke(lines, with: .foreground, style: stroke)

            case .addReviewCard:
                // Authentic `reviewadd@2x.png`: stacked flashcards + bottom-right `+`
                var backCard = Path()
                backCard.move(to: CGPoint(x: w * 0.26, y: h * 0.16))
                backCard.addLine(to: CGPoint(x: w * 0.74, y: h * 0.11))
                backCard.addLine(to: CGPoint(x: w * 0.79, y: h * 0.48))
                ctx.stroke(backCard, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.88, lineCap: .round, lineJoin: .round))
                let card = CGRect(x: w * 0.12, y: h * 0.23, width: w * 0.56, height: h * 0.58)
                ctx.stroke(Path(roundedRect: card, cornerRadius: 2.2), with: .foreground, style: stroke)
                var plus = Path()
                let cx = w * 0.78, cy = h * 0.75, r = w * 0.14
                plus.move(to: CGPoint(x: cx - r, y: cy))
                plus.addLine(to: CGPoint(x: cx + r, y: cy))
                plus.move(to: CGPoint(x: cx, y: cy - r))
                plus.addLine(to: CGPoint(x: cx, y: cy + r))
                ctx.stroke(plus, with: .foreground, style: stroke)

            case .speakerWave:
                var cone = Path()
                cone.move(to: CGPoint(x: w * 0.16, y: h * 0.40))
                cone.addLine(to: CGPoint(x: w * 0.32, y: h * 0.40))
                cone.addLine(to: CGPoint(x: w * 0.54, y: h * 0.22))
                cone.addLine(to: CGPoint(x: w * 0.54, y: h * 0.78))
                cone.addLine(to: CGPoint(x: w * 0.32, y: h * 0.60))
                cone.addLine(to: CGPoint(x: w * 0.16, y: h * 0.60))
                cone.closeSubpath()
                ctx.stroke(cone, with: .foreground, style: stroke)
                var waves = Path()
                waves.addArc(center: CGPoint(x: w * 0.56, y: h * 0.50), radius: w * 0.16, startAngle: .degrees(-42), endAngle: .degrees(42), clockwise: false)
                waves.addArc(center: CGPoint(x: w * 0.56, y: h * 0.50), radius: w * 0.29, startAngle: .degrees(-42), endAngle: .degrees(42), clockwise: false)
                ctx.stroke(waves, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.90, lineCap: .round))

            case .deferClock:
                let circle = CGRect(x: w * 0.13, y: h * 0.13, width: w * 0.74, height: h * 0.74)
                ctx.stroke(Path(ellipseIn: circle), with: .foreground, style: stroke)
                var hands = Path()
                hands.move(to: CGPoint(x: w * 0.50, y: h * 0.29))
                hands.addLine(to: CGPoint(x: w * 0.50, y: h * 0.51))
                hands.addLine(to: CGPoint(x: w * 0.66, y: h * 0.60))
                ctx.stroke(hands, with: .foreground, style: stroke)

            case .undoArc:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.22, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.42))
                p.addArc(center: CGPoint(x: w * 0.58, y: h * 0.60), radius: h * 0.18, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.78))
                p.move(to: CGPoint(x: w * 0.38, y: h * 0.26))
                p.addLine(to: CGPoint(x: w * 0.20, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.38, y: h * 0.58))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .starFilled:
                var star = Path()
                let cx = w * 0.50, cy = h * 0.52
                let outerR = min(w, h) * 0.40
                let innerR = outerR * 0.42
                for i in 0..<10 {
                    let angle = (Double(i) * .pi / 5.0) - (.pi / 2.0)
                    let r = (i % 2 == 0) ? outerR : innerR
                    let pt = CGPoint(x: cx + CGFloat(cos(angle)) * r, y: cy + CGFloat(sin(angle)) * r)
                    if i == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
                }
                star.closeSubpath()
                ctx.fill(star, with: .foreground)

            case .splitDualDrawer:
                let box = CGRect(x: w * 0.12, y: h * 0.15, width: w * 0.76, height: h * 0.70)
                ctx.stroke(Path(roundedRect: box, cornerRadius: 2.2), with: .foreground, style: stroke)
                var mid = Path()
                mid.move(to: CGPoint(x: box.minX, y: h * 0.50))
                mid.addLine(to: CGPoint(x: box.maxX, y: h * 0.50))
                ctx.stroke(mid, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.90, lineCap: .round))

            case .barChart:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.84))
                p.move(to: CGPoint(x: w * 0.28, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.52))
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.24))
                p.move(to: CGPoint(x: w * 0.72, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.40))
                ctx.stroke(p, with: .foreground, style: stroke)
            }
        }
        .frame(width: size, height: size)
    }
}

struct ClozeWrappingFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 4
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 620
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0 && x + sz.width > maxWidth {
                x = 0
                y += lineHeight + verticalSpacing
                lineHeight = 0
            }
            usedWidth = max(usedWidth, min(maxWidth, x + sz.width))
            lineHeight = max(lineHeight, sz.height)
            x += sz.width + horizontalSpacing
        }
        return CGSize(width: max(usedWidth, 1), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > bounds.minX && (x - bounds.minX) + sz.width > maxWidth {
                x = bounds.minX
                y += lineHeight + verticalSpacing
                lineHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(maxWidth, sz.width), height: sz.height))
            lineHeight = max(lineHeight, sz.height)
            x += sz.width + horizontalSpacing
        }
    }
}

// MARK: - Offline Native LaTeX Symbol Beautifier (Zero WebView)

enum OfflineFormulaTextFormatter {
    private static let latexMap: [(String, String)] = [
        (#"\alpha"#, "α"), (#"\beta"#, "β"), (#"\gamma"#, "γ"), (#"\delta"#, "δ"),
        (#"\epsilon"#, "ϵ"), (#"\varepsilon"#, "ε"), (#"\theta"#, "θ"), (#"\lambda"#, "λ"),
        (#"\mu"#, "μ"), (#"\pi"#, "π"), (#"\rho"#, "ρ"), (#"\sigma"#, "σ"),
        (#"\tau"#, "τ"), (#"\phi"#, "ϕ"), (#"\omega"#, "ω"), (#"\Delta"#, "Δ"),
        (#"\Sigma"#, "Σ"), (#"\Omega"#, "Ω"), (#"\Gamma"#, "Γ"), (#"\Lambda"#, "Λ"),
        (#"\sum"#, "∑"), (#"\prod"#, "∏"), (#"\int"#, "∫"), (#"\infty"#, "∞"),
        (#"\partial"#, "∂"), (#"\nabla"#, "∇"), (#"\leq"#, "≤"), (#"\le"#, "≤"),
        (#"\geq"#, "≥"), (#"\ge"#, "≥"), (#"\neq"#, "≠"), (#"\ne"#, "≠"),
        (#"\approx"#, "≈"), (#"\equiv"#, "≡"), (#"\times"#, "×"), (#"\cdot"#, "·"),
        (#"\pm"#, "±"), (#"\rightarrow"#, "→"), (#"\to"#, "→"), (#"\Rightarrow"#, "⇒"),
        (#"\leftrightarrow"#, "↔"), (#"\in"#, "∈"), (#"\notin"#, "∉"), (#"\subset"#, "⊂"),
        (#"\subseteq"#, "⊆"), (#"\cup"#, "∪"), (#"\cap"#, "∩"), (#"\forall"#, "∀"),
        (#"\exists"#, "∃"), (#"\sqrt"#, "√")
    ]

    static func beautify(_ raw: String) -> String {
        guard raw.contains("\\") || raw.contains("$") else { return raw }
        var out = raw.replacingOccurrences(of: "$$", with: "")
        out = out.replacingOccurrences(of: "$", with: "")
        if let fracRegex = try? NSRegularExpression(pattern: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#) {
            let ns = out as NSString
            out = fracRegex.stringByReplacingMatches(
                in: out,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: "($1/$2)"
            )
        }
        for (k, v) in latexMap {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out
    }
}

// MARK: - 120Hz CALayer 3D Perspective Card Flip Host (Zero NSHostingView Off-Center Drift)

struct ReviewCardFlipFaceCacheKey: Equatable {
    let cardID: String
    let contentRevision: UInt64
    let themeRawValue: String
    let isDark: Bool
    let sizeWidth: Int
    let sizeHeight: Int
    let isStarred: Bool
    let resourceCardID: String?
    let hasResourceImage: Bool
    let questionMode: FlashcardQuestionMode
    let clozeRevealMode: ClozeRevealMode
    let activeSingleClozeGroup: Int
    let sessionCommentCount: Int
}

struct ReviewCardFlipFaceCacheEntry {
    let key: ReviewCardFlipFaceCacheKey
    let frontImage: CGImage
    let backImage: CGImage
}

struct ReviewCard3DFlipSession: Equatable {
    let id: UUID
    let frontImage: CGImage
    let backImage: CGImage
    let toBack: Bool
    let cornerRadius: CGFloat
    let isDark: Bool

    init(
        id: UUID = UUID(),
        frontImage: CGImage,
        backImage: CGImage,
        toBack: Bool,
        cornerRadius: CGFloat = MarginTokens.Radius.control,
        isDark: Bool
    ) {
        self.id = id
        self.frontImage = frontImage
        self.backImage = backImage
        self.toBack = toBack
        self.cornerRadius = cornerRadius
        self.isDark = isDark
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.toBack == rhs.toBack
    }
}

@MainActor
enum ReviewCard3DFlipSnapshotter {
    static func renderFace<Content: View>(
        _ content: Content,
        size: CGSize,
        isDark: Bool,
        scale: CGFloat = 2.0
    ) -> CGImage? {
        guard size.width >= 32, size.height >= 32 else { return nil }
        let host = NSHostingView(
            rootView: content
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .environment(\.colorScheme, isDark ? .dark : .light)
        )
        host.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()

        let pixelW = max(1, Int((size.width * scale).rounded()))
        let pixelH = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage
    }
}

struct ReviewCard3DFlipHostView: NSViewRepresentable {
    let session: ReviewCard3DFlipSession
    let onComplete: @MainActor () -> Void

    func makeNSView(context: Context) -> ReviewCard3DFlipNSView {
        let view = ReviewCard3DFlipNSView(frame: .zero)
        view.configure(session: session, onComplete: onComplete)
        return view
    }

    func updateNSView(_ nsView: ReviewCard3DFlipNSView, context: Context) {
        nsView.configure(session: session, onComplete: onComplete)
    }
}

@MainActor
final class ReviewCard3DFlipNSView: NSView {
    private let perspectiveContainerLayer = CALayer()
    private let cardTransformLayer = CATransformLayer()
    private let frontFaceLayer = CALayer()
    private let backFaceLayer = CALayer()
    private let frontDimLayer = CALayer()
    private let backDimLayer = CALayer()
    private let shadowBackingLayer = CALayer()

    private var activeSessionID: UUID?
    private var currentSession: ReviewCard3DFlipSession?
    private var onComplete: (@MainActor () -> Void)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor

        perspectiveContainerLayer.masksToBounds = false
        var perspective = CATransform3DIdentity
        perspective.m34 = MarginTokens.Motion.CardFlip.perspectiveM34
        perspectiveContainerLayer.sublayerTransform = perspective

        shadowBackingLayer.backgroundColor = NSColor.clear.cgColor
        shadowBackingLayer.shadowColor = NSColor.black.cgColor
        shadowBackingLayer.shadowOffset = CGSize(width: 0, height: MarginTokens.Motion.CardFlip.restShadowOffsetY)
        shadowBackingLayer.shadowRadius = MarginTokens.Motion.CardFlip.restShadowRadius
        shadowBackingLayer.shadowOpacity = MarginTokens.Motion.CardFlip.restShadowOpacity(isDark: false)

        cardTransformLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        cardTransformLayer.masksToBounds = false

        frontFaceLayer.isDoubleSided = false
        frontFaceLayer.masksToBounds = true
        frontFaceLayer.contentsGravity = .resize
        frontFaceLayer.contentsScale = 2.0
        frontDimLayer.backgroundColor = NSColor.black.cgColor
        frontDimLayer.opacity = 0
        frontFaceLayer.addSublayer(frontDimLayer)

        backFaceLayer.isDoubleSided = false
        backFaceLayer.masksToBounds = true
        backFaceLayer.contentsGravity = .resize
        backFaceLayer.contentsScale = 2.0
        backFaceLayer.transform = CATransform3DMakeRotation(.pi, 0, 1, 0)
        backDimLayer.backgroundColor = NSColor.black.cgColor
        backDimLayer.opacity = 0
        backFaceLayer.addSublayer(backDimLayer)

        cardTransformLayer.addSublayer(frontFaceLayer)
        cardTransformLayer.addSublayer(backFaceLayer)
        perspectiveContainerLayer.addSublayer(shadowBackingLayer)
        perspectiveContainerLayer.addSublayer(cardTransformLayer)
        layer?.addSublayer(perspectiveContainerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        syncLayerGeometry()
        if let session = currentSession, activeSessionID != session.id, bounds.width > 1, bounds.height > 1 {
            startOrApply(session: session)
        }
    }

    func configure(session: ReviewCard3DFlipSession, onComplete: @escaping @MainActor () -> Void) {
        self.onComplete = onComplete
        let needsApply = activeSessionID != session.id
        self.currentSession = session
        syncLayerGeometry()
        if needsApply, bounds.width > 1, bounds.height > 1 {
            startOrApply(session: session)
        }
    }

    private func syncLayerGeometry() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        perspectiveContainerLayer.frame = bounds
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let cardBounds = CGRect(origin: .zero, size: bounds.size)
        cardTransformLayer.bounds = cardBounds
        cardTransformLayer.position = center
        shadowBackingLayer.bounds = cardBounds
        shadowBackingLayer.position = center
        frontFaceLayer.frame = cardBounds
        frontDimLayer.frame = cardBounds
        backFaceLayer.frame = cardBounds
        backDimLayer.frame = cardBounds
        if let session = currentSession {
            let radius = session.cornerRadius
            frontFaceLayer.cornerRadius = radius
            backFaceLayer.cornerRadius = radius
            shadowBackingLayer.shadowPath = CGPath(
                roundedRect: cardBounds,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
        }
        CATransaction.commit()
    }

    private func startOrApply(session: ReviewCard3DFlipSession) {
        activeSessionID = session.id
        let scale = window?.backingScaleFactor ?? 2.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardTransformLayer.removeAllAnimations()
        frontDimLayer.removeAllAnimations()
        backDimLayer.removeAllAnimations()
        shadowBackingLayer.removeAllAnimations()

        frontFaceLayer.contents = session.frontImage
        frontFaceLayer.contentsScale = scale
        frontFaceLayer.cornerRadius = session.cornerRadius

        backFaceLayer.contents = session.backImage
        backFaceLayer.contentsScale = scale
        backFaceLayer.cornerRadius = session.cornerRadius

        let startAngle: CGFloat = session.toBack ? 0 : .pi
        let endAngle: CGFloat = session.toBack ? .pi : 0
        let restShadowOpacity = MarginTokens.Motion.CardFlip.restShadowOpacity(isDark: session.isDark)
        let peakShadowOpacity = MarginTokens.Motion.CardFlip.peakShadowOpacity(isDark: session.isDark)
        let restShadowOffset = CGSize(width: 0, height: MarginTokens.Motion.CardFlip.restShadowOffsetY)
        let peakShadowOffset = CGSize(width: 0, height: MarginTokens.Motion.CardFlip.peakShadowOffsetY)

        cardTransformLayer.transform = CATransform3DMakeRotation(endAngle, 0, 1, 0)
        shadowBackingLayer.transform = CATransform3DMakeRotation(endAngle, 0, 1, 0)
        frontDimLayer.opacity = 0
        backDimLayer.opacity = 0
        shadowBackingLayer.shadowOpacity = restShadowOpacity
        shadowBackingLayer.shadowRadius = MarginTokens.Motion.CardFlip.restShadowRadius
        shadowBackingLayer.shadowOffset = restShadowOffset
        CATransaction.commit()

        let sessionID = session.id
        let duration = MarginTokens.Motion.CardFlip.duration
        let cp1 = MarginTokens.Motion.CardFlip.timingControlPoint1
        let cp2 = MarginTokens.Motion.CardFlip.timingControlPoint2
        let timing = CAMediaTimingFunction(controlPoints: cp1.0, cp1.1, cp2.0, cp2.1)

        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                guard let self, self.activeSessionID == sessionID else { return }
                self.onComplete?()
            }
        }

        let rotAnim = CABasicAnimation(keyPath: "transform.rotation.y")
        rotAnim.fromValue = startAngle
        rotAnim.toValue = endAngle
        rotAnim.duration = duration
        rotAnim.timingFunction = timing
        cardTransformLayer.add(rotAnim, forKey: "reviewCardFlipRotation")
        shadowBackingLayer.add(rotAnim, forKey: "reviewCardFlipShadowRotation")

        let scaleAnim = CAKeyframeAnimation(keyPath: "transform.scale")
        scaleAnim.values = [CGFloat(1.0), MarginTokens.Motion.CardFlip.midScale, CGFloat(1.0)]
        scaleAnim.keyTimes = [0.0, 0.5, 1.0]
        scaleAnim.duration = duration
        scaleAnim.timingFunction = timing
        cardTransformLayer.add(scaleAnim, forKey: "reviewCardFlipDepthScale")
        shadowBackingLayer.add(scaleAnim, forKey: "reviewCardFlipShadowScale")

        let dimAnim = CAKeyframeAnimation(keyPath: "opacity")
        dimAnim.values = [Float(0.0), MarginTokens.Motion.CardFlip.peakDimOpacity, Float(0.0)]
        dimAnim.keyTimes = [0.0, 0.5, 1.0]
        dimAnim.duration = duration
        dimAnim.timingFunction = timing
        frontDimLayer.add(dimAnim, forKey: "reviewCardFlipDim")
        backDimLayer.add(dimAnim, forKey: "reviewCardFlipDim")

        let shadowOpacityAnim = CAKeyframeAnimation(keyPath: "shadowOpacity")
        shadowOpacityAnim.values = [restShadowOpacity, peakShadowOpacity, restShadowOpacity]
        shadowOpacityAnim.keyTimes = [0.0, 0.5, 1.0]
        shadowOpacityAnim.duration = duration
        shadowOpacityAnim.timingFunction = timing
        shadowBackingLayer.add(shadowOpacityAnim, forKey: "reviewCardFlipShadowOpacity")

        let shadowRadiusAnim = CAKeyframeAnimation(keyPath: "shadowRadius")
        shadowRadiusAnim.values = [
            MarginTokens.Motion.CardFlip.restShadowRadius,
            MarginTokens.Motion.CardFlip.peakShadowRadius,
            MarginTokens.Motion.CardFlip.restShadowRadius
        ]
        shadowRadiusAnim.keyTimes = [0.0, 0.5, 1.0]
        shadowRadiusAnim.duration = duration
        shadowRadiusAnim.timingFunction = timing
        shadowBackingLayer.add(shadowRadiusAnim, forKey: "reviewCardFlipShadowRadius")

        let shadowOffsetAnim = CAKeyframeAnimation(keyPath: "shadowOffset")
        shadowOffsetAnim.values = [
            NSValue(size: restShadowOffset),
            NSValue(size: peakShadowOffset),
            NSValue(size: restShadowOffset)
        ]
        shadowOffsetAnim.keyTimes = [0.0, 0.5, 1.0]
        shadowOffsetAnim.duration = duration
        shadowOffsetAnim.timingFunction = timing
        shadowBackingLayer.add(shadowOffsetAnim, forKey: "reviewCardFlipShadowOffset")

        CATransaction.commit()
    }
}

private struct ReviewPointingHandModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.isEnabled) private var environmentIsEnabled

    func body(content: Content) -> some View {
        content.mn4AppKitCursorShield(.pointingHand, enabled: isEnabled && environmentIsEnabled, priority: 10)
    }
}

extension View {
    func reviewPointingHand(_ isEnabled: Bool = true) -> some View {
        modifier(ReviewPointingHandModifier(isEnabled: isEnabled))
    }
}

// MARK: - Tactile Review Button Styles (Hover, Press Scale, Disabled & Pointing-Hand Cursor)

enum ReviewTactileButtonSurface {
    case ghost(palette: MarginThemePalette, isActive: Bool = false, activeTint: Color? = nil)
    case stageGhost(foreground: Color, isActive: Bool = false)
    case accent(palette: MarginThemePalette)
    case secondary(palette: MarginThemePalette, isActive: Bool = false)
    case row(palette: MarginThemePalette, isSelected: Bool = false)
    case custom
}

struct MN4ReviewTactileButtonStyle: ButtonStyle {
    var surface: ReviewTactileButtonSurface = .custom
    var cornerRadius: CGFloat = MarginTokens.Radius.control
    var pressedScale: CGFloat = 0.975

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            surface: surface,
            cornerRadius: cornerRadius,
            pressedScale: pressedScale
        )
    }

    private struct BodyView: View {
        let configuration: Configuration
        let surface: ReviewTactileButtonSurface
        let cornerRadius: CGFloat
        let pressedScale: CGFloat

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered: Bool = false

        private var backgroundFill: Color {
            guard isEnabled else {
                switch surface {
                case .accent(let palette):
                    return palette.accent.color
                case .secondary(let palette, let isActive):
                    return isActive ? palette.selectionFill.color : palette.cardBackground.color
                default:
                    return .clear
                }
            }
            switch surface {
            case .ghost(let palette, let isActive, let activeTint):
                if isActive {
                    return (activeTint ?? palette.accent.color).opacity(configuration.isPressed ? 0.20 : (isHovered ? 0.16 : 0.12))
                }
                if configuration.isPressed { return palette.pressedFill.color }
                if isHovered { return palette.hoverFill.color }
                return .clear

            case .stageGhost(let foreground, let isActive):
                if isActive {
                    return foreground.opacity(configuration.isPressed ? 0.24 : (isHovered ? 0.20 : 0.15))
                }
                if configuration.isPressed { return foreground.opacity(0.20) }
                if isHovered { return foreground.opacity(0.12) }
                return .clear

            case .accent(let palette):
                return palette.accent.color

            case .secondary(let palette, let isActive):
                if isActive { return palette.selectionFill.color }
                if configuration.isPressed { return palette.pressedFill.color }
                if isHovered { return palette.hoverFill.color }
                return palette.cardBackground.color

            case .row(let palette, let isSelected):
                if isSelected {
                    return palette.selectionFill.color
                }
                if configuration.isPressed { return palette.pressedFill.color }
                if isHovered { return palette.hoverFill.color }
                return .clear

            case .custom:
                return .clear
            }
        }

        @ViewBuilder
        private var overlayHighlight: some View {
            switch surface {
            case .accent(let palette):
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        palette.onAccentForeground.withOpacity(
                            !isEnabled ? 0 : (configuration.isPressed ? 0.14 : (isHovered ? 0.10 : 0))
                        ).color
                    )
            case .secondary(let palette, let isActive):
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        isActive ? palette.accent.withOpacity(0.35).color : palette.cardBorder.color,
                        lineWidth: MarginTokens.Stroke.hairline
                    )
            case .custom:
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(!isEnabled ? 0 : (configuration.isPressed ? 0.08 : (isHovered ? 0.05 : 0))))
            default:
                EmptyView()
            }
        }

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(backgroundFill)
                )
                .overlay {
                    overlayHighlight.allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .opacity(isEnabled ? 1.0 : 0.42)
                .scaleEffect((isEnabled && configuration.isPressed && !reduceMotion) ? pressedScale : 1.0)
                .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
                .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.microHover, reduceMotion: reduceMotion), value: isHovered)
                .onHover { inside in
                    isHovered = inside
                }
                .reviewPointingHand(isEnabled)
        }
    }
}

// MARK: - MarginNote 4 Vibrant Solid FSRS Rating Tokens & Tactile Button Style

enum MN4ReviewRatingVisualTokens {
    static func solidFill(for rating: ReviewRating) -> MarginRGBA {
        switch rating {
        case .again: return MarginTokens.Review.again
        case .hard:  return MarginTokens.Review.hard
        case .good:  return MarginTokens.Review.good
        case .easy:  return MarginTokens.Review.easy
        }
    }

    static var foreground: Color { MarginTokens.Review.ratingForeground.color }
    static var subtitleForeground: Color { MarginTokens.Review.ratingForeground.withOpacity(0.90).color }
    static var keycapFill: Color { MarginTokens.Review.ratingForeground.withOpacity(0.22).color }
    static var keycapBorder: Color { MarginTokens.Review.ratingForeground.withOpacity(0.30).color }
    static var hoverBrightness: Color { MarginTokens.Review.ratingForeground.withOpacity(0.12).color }
    static var pressedShade: Color { MarginTokens.Review.stageBackground.withOpacity(0.24).color }
    static func borderHighlight(isHovered: Bool) -> Color {
        MarginTokens.Review.ratingForeground.withOpacity(isHovered ? 0.28 : 0.12).color
    }
}

struct MN4ReviewRatingButtonStyle: ButtonStyle {
    var rating: ReviewRating
    var isDark: Bool

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, rating: rating, isDark: isDark)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let rating: ReviewRating
        let isDark: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered: Bool = false

        private var solidFill: Color {
            MN4ReviewRatingVisualTokens.solidFill(for: rating).color
        }

        private var stateOverlay: Color {
            guard isEnabled else { return .clear }
            if configuration.isPressed { return MN4ReviewRatingVisualTokens.pressedShade }
            if isHovered { return MN4ReviewRatingVisualTokens.hoverBrightness }
            return .clear
        }

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(solidFill)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(stateOverlay)
                        .allowsHitTesting(false)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .strokeBorder(
                            MN4ReviewRatingVisualTokens.borderHighlight(isHovered: isHovered && isEnabled),
                            lineWidth: MarginTokens.Stroke.hairline
                        )
                        .allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                .shadow(
                    color: MarginTokens.Review.stageBackground.withOpacity(isHovered && isEnabled ? (isDark ? 0.40 : 0.24) : (isDark ? 0.24 : 0.12)).color,
                    radius: isHovered && isEnabled ? 6 : 2,
                    x: 0,
                    y: isHovered && isEnabled ? 2.5 : 1
                )
                .opacity(isEnabled ? 1.0 : 0.42)
                .scaleEffect((isEnabled && configuration.isPressed && !reduceMotion) ? 0.97 : 1.0)
                .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
                .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.microHover, reduceMotion: reduceMotion), value: isHovered)
                .onHover { inside in
                    isHovered = inside
                }
                .reviewPointingHand(isEnabled)
        }
    }
}

// MARK: - Grouped 8x2 Canonical Color Swatch Grid (M3 Cross-Link Parity)

struct ReviewColorSwatchGrid: View {
    @Binding var selection: Int
    let palette: MarginThemePalette
    var sectionTitle: String = "卡片颜色"

    private let columns = Array(repeating: GridItem(.flexible(), spacing: MarginTokens.Spacing.xs), count: 8)

    var body: some View {
        let activeSwatch = MarginTokens.swatch(selection)
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                Text(sectionTitle)
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)
                Spacer(minLength: MarginTokens.Spacing.xs)
                HStack(spacing: MarginTokens.Spacing.xxs) {
                    MarginMN4SwatchDot(
                        colorIndex: activeSwatch.index,
                        size: 9,
                        isSelected: false,
                        onDarkSurface: palette.isDark
                    )
                    Text(activeSwatch.name)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                }
            }

            LazyVGrid(columns: columns, spacing: MarginTokens.Spacing.sm) {
                ForEach(MarginTokens.highlightPalette) { swatch in
                    ReviewColorSwatchCell(
                        swatch: swatch,
                        isSelected: selection == swatch.index,
                        palette: palette
                    ) {
                        selection = swatch.index
                    }
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .padding(.vertical, MarginTokens.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(palette.subtleSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sectionTitle)
    }
}

private struct ReviewColorSwatchCell: View {
    let swatch: MarginHighlightSwatch
    let isSelected: Bool
    let palette: MarginThemePalette
    let action: () -> Void

    @State private var isHovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle()
                        .strokeBorder(MarginTokens.swatchSelectionRing.color, lineWidth: 1.75)
                        .frame(width: 26, height: 26)
                } else if isHovered {
                    Circle()
                        .strokeBorder(palette.cardBorder.color, lineWidth: 1.25)
                        .frame(width: 26, height: 26)
                }

                MarginMN4SwatchDot(
                    colorIndex: swatch.index,
                    size: 20,
                    isSelected: isSelected,
                    onDarkSurface: palette.isDark
                )
            }
            .frame(maxWidth: .infinity, minHeight: 28)
            .contentShape(Rectangle())
            .scaleEffect((isHovered && !reduceMotion) ? 1.06 : 1.0)
            .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.microHover, reduceMotion: reduceMotion), value: isHovered)
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.capsule, pressedScale: 0.90))
        .onHover { hovering in
            isHovered = hovering
        }
        .help(swatch.name)
        .accessibilityLabel("\(swatch.name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("review.colorSwatch.\(swatch.index)")
    }
}
