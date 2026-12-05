import SwiftUI
import AppKit

// MARK: - Native MarginNote 4 icon assets with scalable vector fallbacks
// Native @2x resources supply library, reader, study, and review button silhouettes.
// Composite controls and absent bundles retain the existing foreground-tinted Canvas
// implementations; icon fidelity alone does not establish whole-interface parity.

public enum MarginMN4IconKind: String, CaseIterable, Sendable {
    // Home Library Sidebar & Top 3-Segment Switcher
    case libraryDocuments
    case libraryStudySets
    case libraryAddStudySet
    case libraryMindMap
    case mindMapTree
    case libraryReview
    case libraryAddReview
    case libraryFolder
    case libraryFolderOpen
    case libraryFolderPlus
    case libraryTag
    case libraryTrash
    case libraryGuide
    case librarySettings
    case studySegmentMindMap
    case studySegmentReview
    case studySegmentReader
    case sidebarToggleWithMenu

    // Split Orientation
    case splitLeftMapRightDoc
    case splitLeftDocRightMap
    case splitTopDocBottomMap
    case splitTopMapBottomDoc

    // Reader & Excerpt Floating Capsule
    case toolboxPenAndExcerpt
    case excerptCreateCard
    case excerptMergeIntoCard
    case excerptClozeBracket
    case excerptCommentBubble
    case excerptVisionOCR
    case excerptRecallMask
    case excerptJumpSource

    // MindMap & Outline
    case mindMapAddChild
    case mindMapAddSibling
    case mindMapChildMapPortal
    case mindMapFocusTarget
    case mindMapSummaryFrame
    case mindMapCrossLinkArc
    case outlineHierarchy

    // Unified Chrome, Library, Reader & Canvas Action Glyphs
    case gridView
    case colorPalette
    case listView
    case menuBars
    case sortArrows
    case filterFunnel
    case importDocument
    case exportShare
    case plus
    case minus
    case closeCross
    case checkmark
    case selectionCircleOff
    case selectionCircleOn
    case ellipsis
    case ellipsisCircle
    case chevronLeft
    case chevronRight
    case chevronUp
    case chevronDown
    case search
    case documentSearch
    case readerPageFinder
    case readerContents
    case bookmark
    case bookmarkFilled
    case pin
    case star
    case infoCircle
    case helpMark
    case refresh
    case play
    case renamePencil
    case handPan
    case textCursor
    case marqueeSelect
    case lassoSelect
    case inkPen
    case highlighter
    case eraser
    case cropTrim
    case copyClip
    case setAsTitle
    case autoLayout
    case homeHouse
    case collapseDiagonalArrows
    case singleDocument
    case layoutTreeRight
    case layoutFramework
    case layoutTreeDown
    case layoutRadial
    case layoutFreeform
    case shapeRect
    case shapeArrow
    case extendMargin
    case commandKey
    case imagePhoto
    case fillBorderAndFill
    case fillOnly
    case borderOnly
}

// MARK: - Shared Optical Stroke Resolution

public struct MarginMN4Icon: View {
    public let kind: MarginMN4IconKind
    public var size: CGFloat
    public var lineWidth: CGFloat

    public init(_ kind: MarginMN4IconKind, size: CGFloat = 18.0, lineWidth: CGFloat = 1.50) {
        self.kind = kind
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        if let name = kind.nativeAssetName, let image = MarginMN4NativeAssets.image(named: name) {
            Group {
                if kind == .mindMapAddChild || kind == .mindMapAddSibling {
                    // The reference PNG stores the white plus in RGB rather than
                    // alpha. Convert luminance to a mask so both shape and plus
                    // remain readable under the inherited light/dark foreground.
                    Rectangle().fill(ForegroundStyle())
                        .mask(
                            Image(nsImage: image)
                                .renderingMode(.original)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .colorInvert()
                                .luminanceToAlpha()
                        )
                } else {
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                }
            }
            .frame(width: size, height: size)
            // Use the same native chevron geometry in both directions. Rotating
            // the complete canvas preserves its optical padding and stroke weight.
            .rotationEffect(.degrees(kind == .chevronUp ? 180 : 0))
            .accessibilityHidden(true)
        } else {
            vectorFallback
        }
    }

    @ViewBuilder private var vectorFallback: some View {
        let lw = MarginTokens.IconMetrics.resolveLineWidth(size: size, requested: lineWidth)

        switch kind {
        case .libraryDocuments:
            MN4DocumentBookVectorGlyph(size: size, lineWidth: lw)

        case .libraryStudySets:
            MN4StudySetNotebookVectorGlyph(size: size, lineWidth: lw)

        case .libraryAddStudySet:
            MN4AddStudySetNotebookVectorGlyph(size: size, lineWidth: lw)

        case .libraryMindMap, .mindMapTree, .studySegmentMindMap:
            MN4BranchTreeVectorGlyph(size: size, lineWidth: lw)

        case .libraryReview:
            MN4ReviewClipboardVectorGlyph(size: size, lineWidth: lw, isFilled: true)

        case .studySegmentReview:
            MN4StackedFlashcardsVectorGlyph(size: size, lineWidth: lw)

        case .libraryAddReview:
            MN4AddReviewFlashcardsVectorGlyph(size: size, lineWidth: lw)

        case .libraryFolder:
            MN4FolderVectorGlyph(size: size, lineWidth: lw, isOpen: false, hasPlus: false)

        case .libraryFolderOpen:
            MN4FolderVectorGlyph(size: size, lineWidth: lw, isOpen: true, hasPlus: false)

        case .libraryFolderPlus:
            MN4FolderVectorGlyph(size: size, lineWidth: lw, isOpen: false, hasPlus: true)

        case .libraryTag:
            MN4HashtagVectorGlyph(size: size, lineWidth: lw)

        case .libraryTrash:
            MN4TrashBinVectorGlyph(size: size, lineWidth: lw)

        case .libraryGuide, .readerPageFinder:
            MN4GuideBookVectorGlyph(size: size, lineWidth: lw)

        case .librarySettings:
            MN4GearVectorGlyph(size: size, lineWidth: lw)

        case .studySegmentReader:
            MN4OpenBookReaderVectorGlyph(size: size, lineWidth: lw)

        case .sidebarToggleWithMenu:
            MN4SidebarToggleVectorGlyph(size: size, lineWidth: lw)

        case .splitLeftMapRightDoc:
            MN4SplitPaneVectorGlyph(size: size, lineWidth: lw, mapFirst: true, verticalSplit: true)

        case .splitLeftDocRightMap:
            MN4SplitPaneVectorGlyph(size: size, lineWidth: lw, mapFirst: false, verticalSplit: true)

        case .splitTopDocBottomMap:
            MN4SplitPaneVectorGlyph(size: size, lineWidth: lw, mapFirst: false, verticalSplit: false)

        case .splitTopMapBottomDoc:
            MN4SplitPaneVectorGlyph(size: size, lineWidth: lw, mapFirst: true, verticalSplit: false)

        case .toolboxPenAndExcerpt:
            MN4PenToolboxVectorGlyph(size: size, lineWidth: lw)

        case .excerptCreateCard:
            MN4CreateCardVectorGlyph(size: size, lineWidth: lw)

        case .excerptMergeIntoCard:
            MN4MergeFlowVectorGlyph(size: size, lineWidth: lw)

        case .excerptClozeBracket:
            MN4ClozeBracketVectorGlyph(size: size, lineWidth: lw)

        case .excerptCommentBubble:
            MN4CommentBubbleVectorGlyph(size: size, lineWidth: lw)

        case .excerptVisionOCR:
            MN4VisionOCRVectorGlyph(size: size, lineWidth: lw)

        case .excerptRecallMask:
            MN4RecallEyeMaskVectorGlyph(size: size, lineWidth: lw)

        case .excerptJumpSource:
            MN4JumpSourceVectorGlyph(size: size, lineWidth: lw)

        case .mindMapAddChild:
            MN4AddNodeVectorGlyph(size: size, lineWidth: lw, isChild: true)

        case .mindMapAddSibling:
            MN4AddNodeVectorGlyph(size: size, lineWidth: lw, isChild: false)

        case .mindMapChildMapPortal:
            MN4ChildPortalVectorGlyph(size: size, lineWidth: lw)

        case .mindMapFocusTarget:
            MN4FocusScopeVectorGlyph(size: size, lineWidth: lw)

        case .mindMapSummaryFrame:
            MN4SummaryFrameVectorGlyph(size: size, lineWidth: lw)

        case .mindMapCrossLinkArc:
            MN4CrossLinkArcVectorGlyph(size: size, lineWidth: lw)

        case .outlineHierarchy:
            MN4OutlineTreeVectorGlyph(size: size, lineWidth: lw)

        default:
            MN4ExtendedActionVectorGlyph(kind: kind, size: size, lineWidth: lw)
        }
    }
}

// MARK: - 1. Document Books — reference: books@2x.png (44 × 44 pixels)

public struct MN4DocumentBookVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            var drawing = ctx
            drawing.scaleBy(x: sz.width / 44, y: sz.height / 44)

            // The reference has two overlapping bound covers with page notches.
            var rearBook = Path()
            rearBook.move(to: CGPoint(x: 11, y: 4))
            rearBook.addLine(to: CGPoint(x: 27, y: 4))
            rearBook.addQuadCurve(to: CGPoint(x: 29, y: 6), control: CGPoint(x: 29, y: 4))
            rearBook.addLine(to: CGPoint(x: 29, y: 9))
            rearBook.addLine(to: CGPoint(x: 18, y: 9))
            rearBook.addQuadCurve(to: CGPoint(x: 13, y: 15), control: CGPoint(x: 13, y: 9))
            rearBook.addLine(to: CGPoint(x: 13, y: 27))
            rearBook.addLine(to: CGPoint(x: 10, y: 27))
            rearBook.addQuadCurve(to: CGPoint(x: 9, y: 28), control: CGPoint(x: 9, y: 27))
            rearBook.addQuadCurve(to: CGPoint(x: 10, y: 29), control: CGPoint(x: 9, y: 29))
            rearBook.addLine(to: CGPoint(x: 13, y: 29))
            rearBook.addLine(to: CGPoint(x: 13, y: 32))
            rearBook.addLine(to: CGPoint(x: 11, y: 32))
            rearBook.addQuadCurve(to: CGPoint(x: 6, y: 27), control: CGPoint(x: 6, y: 32))
            rearBook.addLine(to: CGPoint(x: 6, y: 10))
            rearBook.addQuadCurve(to: CGPoint(x: 11, y: 4), control: CGPoint(x: 6, y: 4))
            rearBook.closeSubpath()
            drawing.fill(rearBook, with: .foreground)

            var frontBook = Path()
            frontBook.move(to: CGPoint(x: 21, y: 11.5))
            frontBook.addLine(to: CGPoint(x: 35, y: 11.5))
            frontBook.addQuadCurve(to: CGPoint(x: 39.5, y: 16), control: CGPoint(x: 39.5, y: 11.5))
            frontBook.addLine(to: CGPoint(x: 39.5, y: 30))
            frontBook.addQuadCurve(to: CGPoint(x: 36, y: 34), control: CGPoint(x: 39.5, y: 34))
            frontBook.addLine(to: CGPoint(x: 21, y: 34))
            frontBook.addQuadCurve(to: CGPoint(x: 19, y: 35.5), control: CGPoint(x: 19, y: 34))
            frontBook.addQuadCurve(to: CGPoint(x: 21, y: 37), control: CGPoint(x: 19, y: 37))
            frontBook.addLine(to: CGPoint(x: 38, y: 37))
            frontBook.addQuadCurve(to: CGPoint(x: 39.5, y: 38.5), control: CGPoint(x: 39.5, y: 37))
            frontBook.addQuadCurve(to: CGPoint(x: 38, y: 40), control: CGPoint(x: 39.5, y: 40))
            frontBook.addLine(to: CGPoint(x: 21, y: 40))
            frontBook.addQuadCurve(to: CGPoint(x: 16, y: 35), control: CGPoint(x: 16, y: 40))
            frontBook.addLine(to: CGPoint(x: 16, y: 16.5))
            frontBook.addQuadCurve(to: CGPoint(x: 21, y: 11.5), control: CGPoint(x: 16, y: 11.5))
            frontBook.closeSubpath()
            frontBook.addRoundedRect(
                in: CGRect(x: 21.5, y: 17.5, width: 12, height: 3.5),
                cornerSize: CGSize(width: 1, height: 1)
            )
            // Transparent title plaque keeps the containing surface visible in every theme.
            drawing.fill(frontBook, with: .foreground, style: FillStyle(eoFill: true))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 2. Study Notebook — reference: notebooks@2x.png (44 × 44 pixels)

public struct MN4StudySetNotebookVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            var drawing = ctx
            drawing.scaleBy(x: sz.width / 44, y: sz.height / 44)

            var cover = Path(roundedRect: CGRect(x: 6.5, y: 4, width: 27.5, height: 36), cornerRadius: 3.5)
            cover.addRoundedRect(
                in: CGRect(x: 13, y: 10, width: 13, height: 6),
                cornerSize: CGSize(width: 0.8, height: 0.8)
            )
            drawing.fill(cover, with: .foreground, style: FillStyle(eoFill: true))

            // Four binding rings on the left and three separate index tabs on the right.
            var rings = Path()
            for centerY in [11.5, 17.5, 23.5, 29.5] {
                rings.addRoundedRect(
                    in: CGRect(x: 3, y: centerY - 1.5, width: 10, height: 3),
                    cornerSize: CGSize(width: 1.5, height: 1.5)
                )
            }
            drawing.fill(rings, with: .foreground)

            var tabs = Path()
            for topY in [9.0, 19.0, 29.0] {
                tabs.addRoundedRect(
                    in: CGRect(x: 37, y: topY, width: 3, height: 7),
                    cornerSize: CGSize(width: 1, height: 1)
                )
            }
            drawing.fill(tabs, with: .foreground)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 3. MindMap Branching Tree Vector Glyph (`mindmap0mini@2x.png` — Root + 3 Smooth Branches)

public struct MN4BranchTreeVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            let rootRect = CGRect(x: w * 0.08, y: h * 0.36, width: w * 0.29, height: h * 0.28)
            let topChild = CGRect(x: w * 0.62, y: h * 0.12, width: w * 0.30, height: h * 0.20)
            let midChild = CGRect(x: w * 0.62, y: h * 0.40, width: w * 0.30, height: h * 0.20)
            let botChild = CGRect(x: w * 0.62, y: h * 0.68, width: w * 0.30, height: h * 0.20)

            var wires = Path()
            let start = CGPoint(x: rootRect.maxX, y: rootRect.midY)
            let endTop = CGPoint(x: topChild.minX, y: topChild.midY)
            let endMid = CGPoint(x: midChild.minX, y: midChild.midY)
            let endBot = CGPoint(x: botChild.minX, y: botChild.midY)

            wires.move(to: start)
            wires.addCurve(
                to: endTop,
                control1: CGPoint(x: w * 0.50, y: start.y),
                control2: CGPoint(x: w * 0.48, y: endTop.y)
            )
            wires.move(to: start)
            wires.addLine(to: endMid)
            wires.move(to: start)
            wires.addCurve(
                to: endBot,
                control1: CGPoint(x: w * 0.50, y: start.y),
                control2: CGPoint(x: w * 0.48, y: endBot.y)
            )

            ctx.stroke(wires, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.92, lineCap: .round))
            ctx.stroke(Path(roundedRect: rootRect, cornerRadius: rootRect.height * 0.42), with: .foreground, style: style)
            ctx.stroke(Path(roundedRect: topChild, cornerRadius: topChild.height * 0.45), with: .foreground, style: style)
            ctx.stroke(Path(roundedRect: midChild, cornerRadius: midChild.height * 0.45), with: .foreground, style: style)
            ctx.stroke(Path(roundedRect: botChild, cornerRadius: topChild.height * 0.45), with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 4. Review Clipboards — review30@2x.png (30 × 30) and review2@2x.png (44 × 44)

// Keep the public type name and initializer for existing callers.
public struct MN4StackedFlashcardsVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        MN4ReviewClipboardVectorGlyph(size: size, lineWidth: lineWidth, isFilled: false)
    }
}

private struct MN4ReviewClipboardVectorGlyph: View {
    let size: CGFloat
    let lineWidth: CGFloat
    let isFilled: Bool

    var body: some View {
        Canvas { ctx, sz in
            var drawing = ctx
            if isFilled {
                drawing.scaleBy(x: sz.width / 30, y: sz.height / 30)
                var paper = Path()
                paper.move(to: CGPoint(x: 8, y: 5))
                paper.addLine(to: CGPoint(x: 9.5, y: 5))
                paper.addQuadCurve(to: CGPoint(x: 12, y: 7.5), control: CGPoint(x: 10, y: 7.5))
                paper.addLine(to: CGPoint(x: 18, y: 7.5))
                paper.addQuadCurve(to: CGPoint(x: 20.5, y: 5), control: CGPoint(x: 20, y: 7.5))
                paper.addLine(to: CGPoint(x: 22, y: 5))
                paper.addQuadCurve(to: CGPoint(x: 24, y: 7), control: CGPoint(x: 24, y: 5))
                paper.addLine(to: CGPoint(x: 24, y: 25.5))
                paper.addQuadCurve(to: CGPoint(x: 22.5, y: 27), control: CGPoint(x: 24, y: 27))
                paper.addLine(to: CGPoint(x: 7.5, y: 27))
                paper.addQuadCurve(to: CGPoint(x: 6, y: 25.5), control: CGPoint(x: 6, y: 27))
                paper.addLine(to: CGPoint(x: 6, y: 7))
                paper.addQuadCurve(to: CGPoint(x: 8, y: 5), control: CGPoint(x: 6, y: 5))
                paper.closeSubpath()
                for topY in [11.5, 17.5] {
                    paper.addRoundedRect(
                        in: CGRect(x: 8.5, y: topY, width: 5.5, height: 2),
                        cornerSize: CGSize(width: 0.8, height: 0.8)
                    )
                }

                var check = Path()
                check.move(to: CGPoint(x: 17, y: 11.6))
                check.addLine(to: CGPoint(x: 18.5, y: 13))
                check.addLine(to: CGPoint(x: 21.5, y: 10))
                paper.addPath(check.strokedPath(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)))

                // A single contour avoids an even-odd island where two strokes cross.
                var cross = Path()
                cross.move(to: CGPoint(x: 17.5, y: 16.9))
                cross.addLine(to: CGPoint(x: 19.25, y: 18.65))
                cross.addLine(to: CGPoint(x: 21, y: 16.9))
                cross.addLine(to: CGPoint(x: 21.6, y: 17.5))
                cross.addLine(to: CGPoint(x: 19.85, y: 19.25))
                cross.addLine(to: CGPoint(x: 21.6, y: 21))
                cross.addLine(to: CGPoint(x: 21, y: 21.6))
                cross.addLine(to: CGPoint(x: 19.25, y: 19.85))
                cross.addLine(to: CGPoint(x: 17.5, y: 21.6))
                cross.addLine(to: CGPoint(x: 16.9, y: 21))
                cross.addLine(to: CGPoint(x: 18.65, y: 19.25))
                cross.addLine(to: CGPoint(x: 16.9, y: 17.5))
                cross.closeSubpath()
                paper.addPath(cross)
                drawing.fill(paper, with: .foreground, style: FillStyle(eoFill: true))
                drawing.fill(
                    Path(roundedRect: CGRect(x: 11, y: 2, width: 8, height: 3.5), cornerRadius: 1.5),
                    with: .foreground
                )
            } else {
                drawing.scaleBy(x: sz.width / 44, y: sz.height / 44)
                let strokeWidth = max(2.4, min(3.5, lineWidth * 44 / max(size, 1)))
                var paper = Path()
                paper.move(to: CGPoint(x: 16, y: 5.5))
                paper.addLine(to: CGPoint(x: 12, y: 5.5))
                paper.addQuadCurve(to: CGPoint(x: 8.5, y: 9), control: CGPoint(x: 8.5, y: 5.5))
                paper.addLine(to: CGPoint(x: 8.5, y: 34.5))
                paper.addQuadCurve(to: CGPoint(x: 12, y: 38), control: CGPoint(x: 8.5, y: 38))
                paper.addLine(to: CGPoint(x: 32, y: 38))
                paper.addQuadCurve(to: CGPoint(x: 35.5, y: 34.5), control: CGPoint(x: 35.5, y: 38))
                paper.addLine(to: CGPoint(x: 35.5, y: 9))
                paper.addQuadCurve(to: CGPoint(x: 32, y: 5.5), control: CGPoint(x: 35.5, y: 5.5))
                paper.addLine(to: CGPoint(x: 28, y: 5.5))
                drawing.stroke(
                    paper,
                    with: .foreground,
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
                )

                var clip = Path()
                clip.move(to: CGPoint(x: 15, y: 4.5))
                clip.addLine(to: CGPoint(x: 17.5, y: 4.5))
                clip.addCurve(to: CGPoint(x: 22, y: 0.5), control1: CGPoint(x: 17.5, y: 1.5), control2: CGPoint(x: 19, y: 0.5))
                clip.addCurve(to: CGPoint(x: 26.5, y: 4.5), control1: CGPoint(x: 25, y: 0.5), control2: CGPoint(x: 26.5, y: 1.5))
                clip.addLine(to: CGPoint(x: 29, y: 4.5))
                clip.addLine(to: CGPoint(x: 29, y: 7.5))
                clip.addQuadCurve(to: CGPoint(x: 27, y: 9.5), control: CGPoint(x: 29, y: 9.5))
                clip.addLine(to: CGPoint(x: 17, y: 9.5))
                clip.addQuadCurve(to: CGPoint(x: 15, y: 7.5), control: CGPoint(x: 15, y: 9.5))
                clip.closeSubpath()
                clip.addEllipse(in: CGRect(x: 20.5, y: 3, width: 3, height: 3))
                drawing.fill(clip, with: .foreground, style: FillStyle(eoFill: true))

                for centerY in [19.0, 27.5] {
                    drawing.fill(
                        Path(ellipseIn: CGRect(x: 14.5, y: centerY - 1.5, width: 3, height: 3)),
                        with: .foreground
                    )
                    drawing.fill(
                        Path(roundedRect: CGRect(x: 21, y: centerY - 1.5, width: 8, height: 3), cornerRadius: 1.5),
                        with: .foreground
                    )
                }
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 4B. Library Top Bar `addbook@2x.png` & `reviewadd@2x.png` Glyphs (Even-Odd Halo Cutout + Crisp Circular `+` Badge)

public struct MN4AddStudySetNotebookVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            let frontRect = CGRect(x: w * 0.11, y: h * 0.11, width: w * 0.66, height: h * 0.76)
            let r = max(1.8, w * 0.12)

            let badgeCenter = CGPoint(x: w * 0.735, y: h * 0.735)
            let badgeRadius = w * 0.205
            let badgeMaskR = badgeRadius + lineWidth * 0.90

            // Even-odd mask punching out the bottom-right circular `+` badge halo cleanly across any theme surface
            var notebookMask = Path()
            notebookMask.addRect(CGRect(x: -4, y: -4, width: w + 8, height: h + 8))
            notebookMask.addEllipse(in: CGRect(
                x: badgeCenter.x - badgeMaskR,
                y: badgeCenter.y - badgeMaskR,
                width: badgeMaskR * 2,
                height: badgeMaskR * 2
            ))

            var bookCtx = ctx
            bookCtx.clip(to: notebookMask, style: FillStyle(eoFill: true))
            bookCtx.stroke(Path(roundedRect: frontRect, cornerRadius: r), with: .foreground, style: style)

            let seamX = frontRect.minX + frontRect.width * 0.235
            var seam = Path()
            seam.move(to: CGPoint(x: seamX, y: frontRect.minY + 0.4))
            seam.addLine(to: CGPoint(x: seamX, y: frontRect.maxY - 0.4))
            bookCtx.stroke(
                seam,
                with: .foreground,
                style: StrokeStyle(lineWidth: max(1.05, lineWidth * 0.85), lineCap: .round)
            )

            let plaqueRect = CGRect(
                x: seamX + frontRect.width * 0.15,
                y: frontRect.minY + frontRect.height * 0.19,
                width: frontRect.width * 0.45,
                height: frontRect.height * 0.20
            )
            bookCtx.stroke(
                Path(roundedRect: plaqueRect, cornerRadius: max(0.9, w * 0.055)),
                with: .foreground,
                style: StrokeStyle(lineWidth: max(1.0, lineWidth * 0.80), lineCap: .round, lineJoin: .round)
            )

            // Bottom-right circular `+` badge (`addbook@2x.png`)
            let badgeRect = CGRect(
                x: badgeCenter.x - badgeRadius,
                y: badgeCenter.y - badgeRadius,
                width: badgeRadius * 2,
                height: badgeRadius * 2
            )
            let badgeStroke = StrokeStyle(lineWidth: max(1.12, lineWidth * 0.88), lineCap: .round, lineJoin: .round)
            ctx.stroke(Path(ellipseIn: badgeRect), with: .foreground, style: badgeStroke)

            let arm = badgeRadius * 0.48
            var plus = Path()
            plus.move(to: CGPoint(x: badgeCenter.x - arm, y: badgeCenter.y))
            plus.addLine(to: CGPoint(x: badgeCenter.x + arm, y: badgeCenter.y))
            plus.move(to: CGPoint(x: badgeCenter.x, y: badgeCenter.y - arm))
            plus.addLine(to: CGPoint(x: badgeCenter.x, y: badgeCenter.y + arm))
            ctx.stroke(plus, with: .foreground, style: badgeStroke)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4AddReviewFlashcardsVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            let frontRect = CGRect(x: w * 0.08, y: h * 0.23, width: w * 0.65, height: h * 0.52)
            let backRect = CGRect(x: w * 0.22, y: h * 0.10, width: w * 0.63, height: h * 0.47)
            let r = max(1.8, w * 0.12)

            let badgeCenter = CGPoint(x: w * 0.735, y: h * 0.725)
            let badgeRadius = w * 0.205
            let badgeMaskR = badgeRadius + lineWidth * 0.90

            // Even-odd mask punching out the bottom-right circular `+` badge halo from both stacked flashcards
            var cardExteriorMask = Path()
            cardExteriorMask.addRect(CGRect(x: -4, y: -4, width: w + 8, height: h + 8))
            cardExteriorMask.addEllipse(in: CGRect(
                x: badgeCenter.x - badgeMaskR,
                y: badgeCenter.y - badgeMaskR,
                width: badgeMaskR * 2,
                height: badgeMaskR * 2
            ))

            var cardsCtx = ctx
            cardsCtx.clip(to: cardExteriorMask, style: FillStyle(eoFill: true))

            var backMask = Path()
            backMask.addRect(CGRect(x: -4, y: -4, width: w + 8, height: h + 8))
            backMask.addRoundedRect(
                in: frontRect.insetBy(dx: -lineWidth * 0.58, dy: -lineWidth * 0.58),
                cornerSize: CGSize(width: r + 0.4, height: r + 0.4)
            )
            var backCtx = cardsCtx
            backCtx.clip(to: backMask, style: FillStyle(eoFill: true))
            backCtx.stroke(
                Path(roundedRect: backRect, cornerRadius: r),
                with: .foreground,
                style: StrokeStyle(lineWidth: lineWidth * 0.90, lineCap: .round, lineJoin: .round)
            )

            cardsCtx.stroke(Path(roundedRect: frontRect, cornerRadius: r), with: .foreground, style: style)

            var headerRule = Path()
            let ruleY = frontRect.minY + frontRect.height * 0.34
            headerRule.move(to: CGPoint(x: frontRect.minX + frontRect.width * 0.21, y: ruleY))
            headerRule.addLine(to: CGPoint(x: frontRect.maxX - frontRect.width * 0.22, y: ruleY))
            cardsCtx.stroke(
                headerRule,
                with: .foreground,
                style: StrokeStyle(lineWidth: max(1.0, lineWidth * 0.80), lineCap: .round)
            )

            // Bottom-right circular `+` badge (`reviewadd@2x.png`)
            let badgeRect = CGRect(
                x: badgeCenter.x - badgeRadius,
                y: badgeCenter.y - badgeRadius,
                width: badgeRadius * 2,
                height: badgeRadius * 2
            )
            let badgeStroke = StrokeStyle(lineWidth: max(1.12, lineWidth * 0.88), lineCap: .round, lineJoin: .round)
            ctx.stroke(Path(ellipseIn: badgeRect), with: .foreground, style: badgeStroke)

            let arm = badgeRadius * 0.48
            var plus = Path()
            plus.move(to: CGPoint(x: badgeCenter.x - arm, y: badgeCenter.y))
            plus.addLine(to: CGPoint(x: badgeCenter.x + arm, y: badgeCenter.y))
            plus.move(to: CGPoint(x: badgeCenter.x, y: badgeCenter.y - arm))
            plus.addLine(to: CGPoint(x: badgeCenter.x, y: badgeCenter.y + arm))
            ctx.stroke(plus, with: .foreground, style: badgeStroke)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 5. Official Smooth-Tab Category Folder Vector Glyph (`newfolder@2x.png` / `folder30@2x.png`)

public struct MN4FolderVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62
    public var isOpen: Bool = false
    public var hasPlus: Bool = false

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62, isOpen: Bool = false, hasPlus: Bool = false) {
        self.size = size
        self.lineWidth = lineWidth
        self.isOpen = isOpen
        self.hasPlus = hasPlus
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            let left = w * 0.10
            let right = w * 0.90
            let top = h * 0.17
            let tabBottom = h * 0.30
            let bottom = h * 0.84
            let r = max(2.0, w * 0.13)

            // Smooth cubic-Bezier top-left folder tab silhouette (1:1 `newfolder@2x.png`)
            var folder = Path()
            folder.move(to: CGPoint(x: left, y: top + r))
            folder.addQuadCurve(to: CGPoint(x: left + r, y: top), control: CGPoint(x: left, y: top))
            folder.addLine(to: CGPoint(x: w * 0.37, y: top))
            folder.addCurve(
                to: CGPoint(x: w * 0.49, y: tabBottom),
                control1: CGPoint(x: w * 0.43, y: top),
                control2: CGPoint(x: w * 0.44, y: tabBottom)
            )
            folder.addLine(to: CGPoint(x: right - r, y: tabBottom))
            folder.addQuadCurve(to: CGPoint(x: right, y: tabBottom + r), control: CGPoint(x: right, y: tabBottom))
            folder.addLine(to: CGPoint(x: right, y: bottom - r))
            folder.addQuadCurve(to: CGPoint(x: right - r, y: bottom), control: CGPoint(x: right, y: bottom))
            folder.addLine(to: CGPoint(x: left + r, y: bottom))
            folder.addQuadCurve(to: CGPoint(x: left, y: bottom - r), control: CGPoint(x: left, y: bottom))
            folder.closeSubpath()

            if !hasPlus {
                let pocketTop = isOpen ? h * 0.44 : h * 0.37
                let pocketRect = CGRect(x: left, y: pocketTop, width: right - left, height: bottom - pocketTop)
                var tintCtx = ctx
                tintCtx.opacity = isOpen ? 0.18 : 0.13
                tintCtx.fill(Path(roundedRect: pocketRect, cornerRadius: r), with: .foreground)

                var pocketLip = Path()
                pocketLip.move(to: CGPoint(x: left + 0.6, y: pocketTop))
                pocketLip.addLine(to: CGPoint(x: right - 0.6, y: pocketTop))
                ctx.stroke(
                    pocketLip,
                    with: .foreground,
                    style: StrokeStyle(lineWidth: max(1.08, lineWidth * 0.84), lineCap: .round)
                )
            } else {
                // Authentic `newfolder@2x.png`: open breathing room inside folder belly with centered crisp `+`
                var plus = Path()
                let cx = w * 0.50
                let cy = h * 0.57
                let arm = w * 0.155
                plus.move(to: CGPoint(x: cx - arm, y: cy))
                plus.addLine(to: CGPoint(x: cx + arm, y: cy))
                plus.move(to: CGPoint(x: cx, y: cy - arm))
                plus.addLine(to: CGPoint(x: cx, y: cy + arm))
                ctx.stroke(plus, with: .foreground, style: style)
            }

            ctx.stroke(folder, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 6. Hashtag `#` Vector Glyph (`标签`)

public struct MN4HashtagVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var hash = Path()
            hash.move(to: CGPoint(x: w * 0.41, y: h * 0.16))
            hash.addLine(to: CGPoint(x: w * 0.33, y: h * 0.84))
            hash.move(to: CGPoint(x: w * 0.67, y: h * 0.16))
            hash.addLine(to: CGPoint(x: w * 0.59, y: h * 0.84))
            hash.move(to: CGPoint(x: w * 0.17, y: h * 0.38))
            hash.addLine(to: CGPoint(x: w * 0.84, y: h * 0.38))
            hash.move(to: CGPoint(x: w * 0.16, y: h * 0.62))
            hash.addLine(to: CGPoint(x: w * 0.83, y: h * 0.62))

            ctx.stroke(hash, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 7. Trash Bin Vector Glyph (`trashcan@2x.png` — `回收站`)

public struct MN4TrashBinVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var path = Path()
            // Top lid bar
            path.move(to: CGPoint(x: w * 0.15, y: h * 0.24))
            path.addLine(to: CGPoint(x: w * 0.85, y: h * 0.24))

            // Lid handle arch
            path.move(to: CGPoint(x: w * 0.38, y: h * 0.24))
            path.addLine(to: CGPoint(x: w * 0.38, y: h * 0.15))
            path.addQuadCurve(to: CGPoint(x: w * 0.43, y: h * 0.115), control: CGPoint(x: w * 0.38, y: h * 0.115))
            path.addLine(to: CGPoint(x: w * 0.57, y: h * 0.115))
            path.addQuadCurve(to: CGPoint(x: w * 0.62, y: h * 0.15), control: CGPoint(x: w * 0.62, y: h * 0.115))
            path.addLine(to: CGPoint(x: w * 0.62, y: h * 0.24))

            // Slightly tapered bin body with rounded bottom corners
            path.move(to: CGPoint(x: w * 0.23, y: h * 0.25))
            path.addLine(to: CGPoint(x: w * 0.275, y: h * 0.80))
            path.addQuadCurve(to: CGPoint(x: w * 0.36, y: h * 0.88), control: CGPoint(x: w * 0.28, y: h * 0.88))
            path.addLine(to: CGPoint(x: w * 0.64, y: h * 0.88))
            path.addQuadCurve(to: CGPoint(x: w * 0.725, y: h * 0.80), control: CGPoint(x: w * 0.72, y: h * 0.88))
            path.addLine(to: CGPoint(x: w * 0.77, y: h * 0.25))
            ctx.stroke(path, with: .foreground, style: style)

            // Two inner vertical flutes
            var flutes = Path()
            flutes.move(to: CGPoint(x: w * 0.42, y: h * 0.39))
            flutes.addLine(to: CGPoint(x: w * 0.43, y: h * 0.73))
            flutes.move(to: CGPoint(x: w * 0.58, y: h * 0.39))
            flutes.addLine(to: CGPoint(x: w * 0.57, y: h * 0.73))
            ctx.stroke(
                flutes,
                with: .foreground,
                style: StrokeStyle(lineWidth: max(1.05, lineWidth * 0.85), lineCap: .round)
            )
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 8. Guide Handbook Vector Glyph (`引导`)

public struct MN4GuideBookVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            let rect = CGRect(x: w * 0.16, y: h * 0.11, width: w * 0.68, height: h * 0.78)
            ctx.stroke(Path(roundedRect: rect, cornerRadius: max(2.0, w * 0.13)), with: .foreground, style: style)

            // Bookmark ribbon notch hanging from top-right
            var ribbon = Path()
            let rx1 = w * 0.52
            let rx2 = w * 0.70
            ribbon.move(to: CGPoint(x: rx1, y: rect.minY))
            ribbon.addLine(to: CGPoint(x: rx1, y: h * 0.46))
            ribbon.addLine(to: CGPoint(x: (rx1 + rx2) * 0.5, y: h * 0.38))
            ribbon.addLine(to: CGPoint(x: rx2, y: h * 0.46))
            ribbon.addLine(to: CGPoint(x: rx2, y: rect.minY))
            ctx.stroke(
                ribbon,
                with: .foreground,
                style: StrokeStyle(lineWidth: max(1.05, lineWidth * 0.88), lineCap: .round, lineJoin: .round)
            )

            // Bottom spine & guide bar
            var baseRule = Path()
            baseRule.move(to: CGPoint(x: rect.minX + w * 0.13, y: h * 0.69))
            baseRule.addLine(to: CGPoint(x: rect.maxX - w * 0.14, y: h * 0.69))
            ctx.stroke(
                baseRule,
                with: .foreground,
                style: StrokeStyle(lineWidth: max(1.05, lineWidth * 0.86), lineCap: .round)
            )
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 9. Precision Gear Vector Glyph (`settings@2x.png` — `设置`)

public struct MN4GearVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let cx = sz.width * 0.5
            let cy = sz.height * 0.5
            let s = min(sz.width, sz.height)
            let rOuter = s * 0.425
            let rValley = s * 0.315
            let rInner = s * 0.155
            let teeth = 8
            let sector = (.pi * 2.0) / Double(teeth)
            let profile: [(Double, CGFloat)] = [
                (0.15, rValley),
                (0.29, rOuter),
                (0.71, rOuter),
                (0.85, rValley)
            ]

            var gear = Path()
            var isFirst = true
            for t in 0..<teeth {
                let base = Double(t) * sector - sector * 0.5
                for (frac, r) in profile {
                    let angle = base + frac * sector
                    let pt = CGPoint(
                        x: cx + CGFloat(cos(angle)) * r,
                        y: cy + CGFloat(sin(angle)) * r
                    )
                    if isFirst {
                        gear.move(to: pt)
                        isFirst = false
                    } else {
                        gear.addLine(to: pt)
                    }
                }
            }
            gear.closeSubpath()

            let style = StrokeStyle(lineWidth: lineWidth * 0.94, lineCap: .round, lineJoin: .round)
            ctx.stroke(gear, with: .foreground, style: style)

            let hub = CGRect(x: cx - rInner, y: cy - rInner, width: rInner * 2, height: rInner * 2)
            ctx.stroke(Path(ellipseIn: hub), with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 10. Reader Mode Page — read_mode@2x.png (50 × 50 pixels)

// Historical public name retained; the reader mode reference is a folded page.
public struct MN4OpenBookReaderVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            var drawing = ctx
            drawing.scaleBy(x: sz.width / 50, y: sz.height / 50)

            var paper = Path()
            paper.move(to: CGPoint(x: 14, y: 6))
            paper.addLine(to: CGPoint(x: 28, y: 6))
            paper.addLine(to: CGPoint(x: 39, y: 17))
            paper.addLine(to: CGPoint(x: 39, y: 40))
            paper.addQuadCurve(to: CGPoint(x: 35, y: 44), control: CGPoint(x: 39, y: 44))
            paper.addLine(to: CGPoint(x: 14, y: 44))
            paper.addQuadCurve(to: CGPoint(x: 10, y: 40), control: CGPoint(x: 10, y: 44))
            paper.addLine(to: CGPoint(x: 10, y: 10))
            paper.addQuadCurve(to: CGPoint(x: 14, y: 6), control: CGPoint(x: 10, y: 6))
            paper.closeSubpath()

            var fold = Path()
            fold.move(to: CGPoint(x: 28, y: 10))
            fold.addLine(to: CGPoint(x: 35, y: 17))
            fold.addLine(to: CGPoint(x: 28, y: 17))
            fold.closeSubpath()
            paper.addPath(fold)
            paper.addRoundedRect(
                in: CGRect(x: 16, y: 25, width: 17, height: 2.7),
                cornerSize: CGSize(width: 1.2, height: 1.2)
            )
            paper.addRoundedRect(
                in: CGRect(x: 16, y: 31, width: 14, height: 2.5),
                cornerSize: CGSize(width: 1.1, height: 1.1)
            )
            drawing.fill(paper, with: .foreground, style: FillStyle(eoFill: true))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 11. Official Sidebar Toggle Vector Glyph (`sidebar@2x.png`: Window Frame + 32% Split + 3 Menu Bars)

public struct MN4SidebarToggleVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            let frameRect = CGRect(x: w * 0.10, y: h * 0.16, width: w * 0.80, height: h * 0.68)
            let r = max(2.2, w * 0.14)
            ctx.stroke(Path(roundedRect: frameRect, cornerRadius: r), with: .foreground, style: style)

            let divX = frameRect.minX + frameRect.width * 0.32
            var inner = Path()
            inner.move(to: CGPoint(x: divX, y: frameRect.minY + 0.4))
            inner.addLine(to: CGPoint(x: divX, y: frameRect.maxY - 0.4))
            ctx.stroke(
                inner,
                with: .foreground,
                style: StrokeStyle(lineWidth: max(1.15, lineWidth * 0.90), lineCap: .round)
            )

            // The original has three subdued rows inside the narrow sidebar.
            var menuBars = Path()
            let barX1 = frameRect.minX + frameRect.width * 0.095
            let barX2 = divX - frameRect.width * 0.095
            for row in [0.25, 0.40, 0.55] {
                let y = frameRect.minY + frameRect.height * row
                menuBars.move(to: CGPoint(x: barX1, y: y))
                menuBars.addLine(to: CGPoint(x: barX2, y: y))
            }
            var menuContext = ctx
            menuContext.opacity = 0.66
            menuContext.stroke(
                menuBars,
                with: .foreground,
                style: StrokeStyle(lineWidth: max(0.85, lineWidth * 0.62), lineCap: .round)
            )
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 12. Split Orientation Vector Glyph (Miniature Branch vs Doc Lines)

public struct MN4SplitPaneVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62
    public var mapFirst: Bool
    public var verticalSplit: Bool

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62, mapFirst: Bool = true, verticalSplit: Bool = true) {
        self.size = size
        self.lineWidth = lineWidth
        self.mapFirst = mapFirst
        self.verticalSplit = verticalSplit
    }

    public var body: some View {
        Canvas { ctx, sz in
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            let innerStyle = StrokeStyle(lineWidth: max(1.12, lineWidth * 0.80), lineCap: .round, lineJoin: .round)
            let outer = CGRect(x: sz.width * 0.10, y: sz.height * 0.15, width: sz.width * 0.80, height: sz.height * 0.70)
            ctx.stroke(Path(roundedRect: outer, cornerRadius: max(2.2, sz.width * 0.14)), with: .foreground, style: style)

            var divider = Path()
            let firstPane: CGRect
            let secondPane: CGRect
            if verticalSplit {
                divider.move(to: CGPoint(x: outer.midX, y: outer.minY + 0.4))
                divider.addLine(to: CGPoint(x: outer.midX, y: outer.maxY - 0.4))
                firstPane = CGRect(x: outer.minX, y: outer.minY, width: outer.width * 0.5, height: outer.height)
                secondPane = CGRect(x: outer.midX, y: outer.minY, width: outer.width * 0.5, height: outer.height)
            } else {
                divider.move(to: CGPoint(x: outer.minX + 0.4, y: outer.midY))
                divider.addLine(to: CGPoint(x: outer.maxX - 0.4, y: outer.midY))
                firstPane = CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: outer.height * 0.5)
                secondPane = CGRect(x: outer.minX, y: outer.midY, width: outer.width, height: outer.height * 0.5)
            }
            ctx.stroke(divider, with: .foreground, style: StrokeStyle(lineWidth: max(1.18, lineWidth * 0.88)))

            let mapRect = mapFirst ? firstPane : secondPane
            let docRect = mapFirst ? secondPane : firstPane

            // Miniature MindMap branch glyph (root dot + 2 small branch ticks)
            let dotR = max(1.25, sz.width * 0.072)
            let rootPt = CGPoint(x: mapRect.midX - mapRect.width * 0.15, y: mapRect.midY)
            ctx.fill(
                Path(ellipseIn: CGRect(x: rootPt.x - dotR, y: rootPt.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .foreground
            )
            var branch = Path()
            branch.move(to: rootPt)
            branch.addLine(to: CGPoint(x: mapRect.midX + mapRect.width * 0.22, y: mapRect.midY - mapRect.height * 0.18))
            branch.move(to: rootPt)
            branch.addLine(to: CGPoint(x: mapRect.midX + mapRect.width * 0.22, y: mapRect.midY + mapRect.height * 0.18))
            ctx.stroke(branch, with: .foreground, style: innerStyle)

            // Miniature 2-line Document text glyph
            var docLines = Path()
            let dx = docRect.width * 0.24
            let dy = docRect.height * 0.15
            docLines.move(to: CGPoint(x: docRect.midX - dx, y: docRect.midY - dy))
            docLines.addLine(to: CGPoint(x: docRect.midX + dx, y: docRect.midY - dy))
            docLines.move(to: CGPoint(x: docRect.midX - dx, y: docRect.midY + dy))
            docLines.addLine(to: CGPoint(x: docRect.midX + dx * 0.65, y: docRect.midY + dy))
            var docCtx = ctx
            docCtx.opacity = 0.84
            docCtx.stroke(docLines, with: .foreground, style: innerStyle)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 13. Excerpt & Reader Vector Glyphs

public struct MN4PenToolboxVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var pen = Path()
            // Nib cone + collar + barrel
            pen.move(to: CGPoint(x: w * 0.16, y: h * 0.82))
            pen.addLine(to: CGPoint(x: w * 0.25, y: h * 0.54))
            pen.addLine(to: CGPoint(x: w * 0.67, y: h * 0.12))
            pen.addLine(to: CGPoint(x: w * 0.84, y: h * 0.29))
            pen.addLine(to: CGPoint(x: w * 0.42, y: h * 0.71))
            pen.closeSubpath()

            // Collar ferrule ring
            pen.move(to: CGPoint(x: w * 0.31, y: h * 0.48))
            pen.addLine(to: CGPoint(x: w * 0.48, y: h * 0.65))

            // Excerpt baseline rule
            pen.move(to: CGPoint(x: w * 0.46, y: h * 0.85))
            pen.addLine(to: CGPoint(x: w * 0.88, y: h * 0.85))

            ctx.stroke(pen, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4CreateCardVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var card = Path()
            card.move(to: CGPoint(x: w * 0.50, y: h * 0.82))
            card.addLine(to: CGPoint(x: w * 0.22, y: h * 0.82))
            card.addQuadCurve(to: CGPoint(x: w * 0.12, y: h * 0.72), control: CGPoint(x: w * 0.12, y: h * 0.82))
            card.addLine(to: CGPoint(x: w * 0.12, y: h * 0.26))
            card.addQuadCurve(to: CGPoint(x: w * 0.22, y: h * 0.16), control: CGPoint(x: w * 0.12, y: h * 0.16))
            card.addLine(to: CGPoint(x: w * 0.74, y: h * 0.16))
            card.addQuadCurve(to: CGPoint(x: w * 0.84, y: h * 0.26), control: CGPoint(x: w * 0.84, y: h * 0.16))
            card.addLine(to: CGPoint(x: w * 0.84, y: h * 0.45))

            card.move(to: CGPoint(x: w * 0.13, y: h * 0.36))
            card.addLine(to: CGPoint(x: w * 0.83, y: h * 0.36))

            // Crisp plus badge at bottom-right (`addtomap@2x.png`)
            let cx = w * 0.74, cy = h * 0.72, r = w * 0.155
            card.move(to: CGPoint(x: cx - r, y: cy))
            card.addLine(to: CGPoint(x: cx + r, y: cy))
            card.move(to: CGPoint(x: cx, y: cy - r))
            card.addLine(to: CGPoint(x: cx, y: cy + r))

            ctx.stroke(card, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4MergeFlowVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var flow = Path()
            let join = CGPoint(x: w * 0.56, y: h * 0.50)
            let tip = CGPoint(x: w * 0.88, y: h * 0.50)

            flow.move(to: CGPoint(x: w * 0.14, y: h * 0.24))
            flow.addCurve(to: join, control1: CGPoint(x: w * 0.38, y: h * 0.24), control2: CGPoint(x: w * 0.40, y: h * 0.50))

            flow.move(to: CGPoint(x: w * 0.14, y: h * 0.76))
            flow.addCurve(to: join, control1: CGPoint(x: w * 0.38, y: h * 0.76), control2: CGPoint(x: w * 0.40, y: h * 0.50))

            flow.move(to: join)
            flow.addLine(to: tip)

            flow.move(to: CGPoint(x: w * 0.70, y: h * 0.33))
            flow.addLine(to: tip)
            flow.addLine(to: CGPoint(x: w * 0.70, y: h * 0.67))

            ctx.stroke(flow, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4ClozeBracketVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            var brackets = Path()
            // Left `[` (`reviewcloze@2x.png`)
            brackets.move(to: CGPoint(x: w * 0.31, y: h * 0.20))
            brackets.addLine(to: CGPoint(x: w * 0.14, y: h * 0.20))
            brackets.addLine(to: CGPoint(x: w * 0.14, y: h * 0.80))
            brackets.addLine(to: CGPoint(x: w * 0.31, y: h * 0.80))
            // Right `]`
            brackets.move(to: CGPoint(x: w * 0.69, y: h * 0.20))
            brackets.addLine(to: CGPoint(x: w * 0.86, y: h * 0.20))
            brackets.addLine(to: CGPoint(x: w * 0.86, y: h * 0.80))
            brackets.addLine(to: CGPoint(x: w * 0.69, y: h * 0.80))
            ctx.stroke(brackets, with: .foreground, style: style)

            let dotR = max(1.2, w * 0.072)
            for xFrac in [0.36, 0.50, 0.64] {
                let d = CGRect(x: w * xFrac - dotR, y: h * 0.50 - dotR, width: dotR * 2, height: dotR * 2)
                ctx.fill(Path(ellipseIn: d), with: .foreground)
            }
        }
        .frame(width: size, height: size)
    }
}

public struct MN4CommentBubbleVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var bubble = Path()
            let r = max(2.2, w * 0.145)
            let left = w * 0.12, right = w * 0.88, top = h * 0.16, bot = h * 0.72
            bubble.move(to: CGPoint(x: left + r, y: top))
            bubble.addLine(to: CGPoint(x: right - r, y: top))
            bubble.addQuadCurve(to: CGPoint(x: right, y: top + r), control: CGPoint(x: right, y: top))
            bubble.addLine(to: CGPoint(x: right, y: bot - r))
            bubble.addQuadCurve(to: CGPoint(x: right - r, y: bot), control: CGPoint(x: right, y: bot))
            bubble.addLine(to: CGPoint(x: w * 0.44, y: bot))
            bubble.addLine(to: CGPoint(x: w * 0.25, y: h * 0.88))
            bubble.addLine(to: CGPoint(x: w * 0.27, y: bot))
            bubble.addLine(to: CGPoint(x: left + r, y: bot))
            bubble.addQuadCurve(to: CGPoint(x: left, y: bot - r), control: CGPoint(x: left, y: bot))
            bubble.addLine(to: CGPoint(x: left, y: top + r))
            bubble.addQuadCurve(to: CGPoint(x: left + r, y: top), control: CGPoint(x: left, y: top))
            bubble.closeSubpath()

            bubble.move(to: CGPoint(x: w * 0.28, y: h * 0.37))
            bubble.addLine(to: CGPoint(x: w * 0.72, y: h * 0.37))
            bubble.move(to: CGPoint(x: w * 0.28, y: h * 0.53))
            bubble.addLine(to: CGPoint(x: w * 0.58, y: h * 0.53))

            ctx.stroke(bubble, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4VisionOCRVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var vf = Path()
            let m: CGFloat = w * 0.12
            let c: CGFloat = w * 0.20
            // 4 viewfinder corners
            vf.move(to: CGPoint(x: m, y: m + c)); vf.addLine(to: CGPoint(x: m, y: m)); vf.addLine(to: CGPoint(x: m + c, y: m))
            vf.move(to: CGPoint(x: w - m - c, y: m)); vf.addLine(to: CGPoint(x: w - m, y: m)); vf.addLine(to: CGPoint(x: w - m, y: m + c))
            vf.move(to: CGPoint(x: m, y: h - m - c)); vf.addLine(to: CGPoint(x: m, y: h - m)); vf.addLine(to: CGPoint(x: m + c, y: h - m))
            vf.move(to: CGPoint(x: w - m - c, y: h - m)); vf.addLine(to: CGPoint(x: w - m, y: h - m)); vf.addLine(to: CGPoint(x: w - m, y: h - m - c))

            // Crisp 'A' inside viewfinder
            vf.move(to: CGPoint(x: w * 0.34, y: h * 0.70))
            vf.addLine(to: CGPoint(x: w * 0.50, y: h * 0.30))
            vf.addLine(to: CGPoint(x: w * 0.66, y: h * 0.70))
            vf.move(to: CGPoint(x: w * 0.39, y: h * 0.56))
            vf.addLine(to: CGPoint(x: w * 0.61, y: h * 0.56))

            ctx.stroke(vf, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4RecallEyeMaskVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var eye = Path()
            eye.move(to: CGPoint(x: w * 0.10, y: h * 0.50))
            eye.addQuadCurve(to: CGPoint(x: w * 0.90, y: h * 0.50), control: CGPoint(x: w * 0.50, y: h * 0.14))
            eye.addQuadCurve(to: CGPoint(x: w * 0.10, y: h * 0.50), control: CGPoint(x: w * 0.50, y: h * 0.86))
            ctx.stroke(eye, with: .foreground, style: style)

            let r = min(w, h) * 0.135
            ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.50 - r, y: h * 0.50 - r, width: r * 2, height: r * 2)), with: .foreground, style: style)

            var slash = Path()
            slash.move(to: CGPoint(x: w * 0.18, y: h * 0.84))
            slash.addLine(to: CGPoint(x: w * 0.82, y: h * 0.16))
            ctx.stroke(slash, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4JumpSourceVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var page = Path()
            page.move(to: CGPoint(x: w * 0.50, y: h * 0.14))
            page.addLine(to: CGPoint(x: w * 0.24, y: h * 0.14))
            page.addQuadCurve(to: CGPoint(x: w * 0.14, y: h * 0.24), control: CGPoint(x: w * 0.14, y: h * 0.14))
            page.addLine(to: CGPoint(x: w * 0.14, y: h * 0.78))
            page.addQuadCurve(to: CGPoint(x: w * 0.24, y: h * 0.88), control: CGPoint(x: w * 0.14, y: h * 0.88))
            page.addLine(to: CGPoint(x: w * 0.76, y: h * 0.88))
            page.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.78), control: CGPoint(x: w * 0.86, y: h * 0.88))
            page.addLine(to: CGPoint(x: w * 0.86, y: h * 0.50))

            // Inward arrow jumping back into source document highlight
            page.move(to: CGPoint(x: w * 0.86, y: h * 0.16))
            page.addLine(to: CGPoint(x: w * 0.44, y: h * 0.58))
            page.move(to: CGPoint(x: w * 0.44, y: h * 0.36))
            page.addLine(to: CGPoint(x: w * 0.44, y: h * 0.58))
            page.addLine(to: CGPoint(x: w * 0.66, y: h * 0.58))

            // Source text line inside page
            page.move(to: CGPoint(x: w * 0.28, y: h * 0.73))
            page.addLine(to: CGPoint(x: w * 0.68, y: h * 0.73))

            ctx.stroke(page, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 14. MindMap & Outliner Vector Glyphs

public struct MN4AddNodeVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62
    public var isChild: Bool

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62, isChild: Bool) {
        self.size = size
        self.lineWidth = lineWidth
        self.isChild = isChild
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            if isChild {
                // Authentic `addchild50@2x.png`: top-left parent pill + L-elbow stem to bottom-right `+` child pill
                let parent = CGRect(x: w * 0.08, y: h * 0.14, width: w * 0.56, height: h * 0.24)
                ctx.stroke(Path(roundedRect: parent, cornerRadius: 2.1), with: .foreground, style: style)

                var stemAndPlus = Path()
                stemAndPlus.move(to: CGPoint(x: w * 0.24, y: parent.maxY))
                stemAndPlus.addLine(to: CGPoint(x: w * 0.24, y: h * 0.70))
                stemAndPlus.addLine(to: CGPoint(x: w * 0.44, y: h * 0.70))

                let child = CGRect(x: w * 0.44, y: h * 0.56, width: w * 0.48, height: h * 0.28)
                ctx.stroke(Path(roundedRect: child, cornerRadius: 2.1), with: .foreground, style: style)

                let cx = child.midX, cy = child.midY, arm = w * 0.09
                stemAndPlus.move(to: CGPoint(x: cx - arm, y: cy))
                stemAndPlus.addLine(to: CGPoint(x: cx + arm, y: cy))
                stemAndPlus.move(to: CGPoint(x: cx, y: cy - arm))
                stemAndPlus.addLine(to: CGPoint(x: cx, y: cy + arm))
                ctx.stroke(stemAndPlus, with: .foreground, style: style)
            } else {
                // Authentic `addsibling50@2x.png`: top sibling pill + vertical connector to bottom `+` pill
                let topNode = CGRect(x: w * 0.16, y: h * 0.12, width: w * 0.68, height: h * 0.26)
                let botNode = CGRect(x: w * 0.16, y: h * 0.60, width: w * 0.68, height: h * 0.28)
                ctx.stroke(Path(roundedRect: topNode, cornerRadius: 2.1), with: .foreground, style: style)
                ctx.stroke(Path(roundedRect: botNode, cornerRadius: 2.1), with: .foreground, style: style)

                var stemAndPlus = Path()
                stemAndPlus.move(to: CGPoint(x: w * 0.50, y: topNode.maxY))
                stemAndPlus.addLine(to: CGPoint(x: w * 0.50, y: botNode.minY))

                let cx = botNode.midX, cy = botNode.midY, arm = w * 0.10
                stemAndPlus.move(to: CGPoint(x: cx - arm, y: cy))
                stemAndPlus.addLine(to: CGPoint(x: cx + arm, y: cy))
                stemAndPlus.move(to: CGPoint(x: cx, y: cy - arm))
                stemAndPlus.addLine(to: CGPoint(x: cx, y: cy + arm))
                ctx.stroke(stemAndPlus, with: .foreground, style: style)
            }
        }
        .frame(width: size, height: size)
    }
}

public struct MN4ChildPortalVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var p = Path()
            p.move(to: CGPoint(x: w * 0.52, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.22, y: h * 0.16))
            p.addQuadCurve(to: CGPoint(x: w * 0.12, y: h * 0.26), control: CGPoint(x: w * 0.12, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.12, y: h * 0.78))
            p.addQuadCurve(to: CGPoint(x: w * 0.22, y: h * 0.88), control: CGPoint(x: w * 0.12, y: h * 0.88))
            p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.88))
            p.addQuadCurve(to: CGPoint(x: w * 0.84, y: h * 0.78), control: CGPoint(x: w * 0.84, y: h * 0.88))
            p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.48))

            // Portal enter arrow top-right
            p.move(to: CGPoint(x: w * 0.44, y: h * 0.56))
            p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.14))
            p.move(to: CGPoint(x: w * 0.64, y: h * 0.14))
            p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.14))
            p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.36))

            ctx.stroke(p, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4FocusScopeVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let cx = sz.width * 0.5
            let cy = sz.height * 0.5
            let r = min(sz.width, sz.height) * 0.32
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round)

            ctx.stroke(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)), with: .foreground, style: style)

            var ticks = Path()
            let outer = min(sz.width, sz.height) * 0.45
            let inner = min(sz.width, sz.height) * 0.22
            ticks.move(to: CGPoint(x: cx, y: cy - outer)); ticks.addLine(to: CGPoint(x: cx, y: cy - inner))
            ticks.move(to: CGPoint(x: cx, y: cy + inner)); ticks.addLine(to: CGPoint(x: cx, y: cy + outer))
            ticks.move(to: CGPoint(x: cx - outer, y: cy)); ticks.addLine(to: CGPoint(x: cx - inner, y: cy))
            ticks.move(to: CGPoint(x: cx + inner, y: cy)); ticks.addLine(to: CGPoint(x: cx + outer, y: cy))
            ctx.stroke(ticks, with: .foreground, style: style)

            let dotR = max(1.2, sz.width * 0.075)
            ctx.fill(Path(ellipseIn: CGRect(x: cx - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2)), with: .foreground)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4SummaryFrameVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let frameRect = CGRect(x: w * 0.12, y: h * 0.20, width: w * 0.76, height: h * 0.66)
            ctx.stroke(
                Path(roundedRect: frameRect, cornerRadius: max(2.4, w * 0.15)),
                with: .foreground,
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [2.8, 2.2])
            )

            // Header pill tag at top-left
            let tagRect = CGRect(x: w * 0.20, y: h * 0.10, width: w * 0.38, height: h * 0.18)
            ctx.fill(Path(roundedRect: tagRect, cornerRadius: 1.6), with: .foreground)
        }
        .frame(width: size, height: size)
    }
}

public struct MN4CrossLinkArcVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            let p1 = CGPoint(x: w * 0.20, y: h * 0.76)
            let p2 = CGPoint(x: w * 0.80, y: h * 0.24)
            let r = max(1.8, w * 0.115)

            ctx.stroke(Path(ellipseIn: CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2)), with: .foreground, style: style)
            ctx.stroke(Path(ellipseIn: CGRect(x: p2.x - r, y: p2.y - r, width: r * 2, height: r * 2)), with: .foreground, style: style)

            var arc = Path()
            arc.move(to: CGPoint(x: p1.x + r, y: p1.y - 0.5))
            arc.addCurve(
                to: CGPoint(x: p2.x - r, y: p2.y + 0.5),
                control1: CGPoint(x: w * 0.58, y: h * 0.78),
                control2: CGPoint(x: w * 0.42, y: h * 0.22)
            )
            ctx.stroke(arc, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Official Outliner Glyph (`outliner64@2x.png`: Row 1 Root Bullet + Bar, Rows 2–3 Indented Bullets + Bars)

public struct MN4OutlineTreeVectorGlyph: View {
    public var size: CGFloat = 17.5
    public var lineWidth: CGFloat = 1.62

    public init(size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round)

            let rows: [(indent: CGFloat, y: CGFloat, dotScale: CGFloat)] = [
                (0.14, 0.23, 0.086),
                (0.30, 0.50, 0.078),
                (0.30, 0.77, 0.078)
            ]
            var lines = Path()
            for row in rows {
                let dotR = max(1.30, w * row.dotScale)
                let dotX = w * row.indent
                let dotY = h * row.y
                ctx.fill(
                    Path(ellipseIn: CGRect(x: dotX - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2)),
                    with: .foreground
                )
                lines.move(to: CGPoint(x: dotX + w * 0.16, y: dotY))
                lines.addLine(to: CGPoint(x: w * 0.89, y: dotY))
            }
            ctx.stroke(lines, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - MN4 Circular Color Swatch (Colored Fill + Pink-Purple Selection Ring)

public struct MarginMN4SwatchDot: View {
    public let colorIndex: Int
    public var size: CGFloat
    public var isSelected: Bool
    public var onDarkSurface: Bool

    public init(colorIndex: Int, size: CGFloat = 18, isSelected: Bool = false, onDarkSurface: Bool = false) {
        self.colorIndex = colorIndex
        self.size = size
        self.isSelected = isSelected
        self.onDarkSurface = onDarkSurface
    }

    public var body: some View {
        let swatch = MarginTokens.swatch(colorIndex)
        let fillRGBA = onDarkSurface ? swatch.base : swatch.headerBandLight
        let diameter = max(0, size)
        let ringWidth = min(2, diameter * 0.10)
        let borderWidth = min(MarginTokens.hairlineWidth, diameter * 0.10)

        Circle()
            .fill(fillRGBA.color)
            .overlay {
                Circle()
                    .strokeBorder(
                        isSelected
                            ? MarginTokens.swatchSelectionRing.color
                            : swatch.cardHeader.withOpacity(onDarkSurface ? 0.25 : 0.18).color,
                        lineWidth: isSelected ? ringWidth : borderWidth
                    )
            }
            // The ring remains inside the existing dot bounds, including compact penbox cells.
            .frame(width: diameter, height: diameter)
    }
}

// MARK: - 15. Extended MN4 Action Vector Glyphs (1:1 `shelf`, `shelflist`, `sort`, `addfile`, `pen-line`, `highlighter-line`, `eraser-line`, `lasso-line`, `ImageSelectedOn`)

public struct MN4ExtendedActionVectorGlyph: View {
    @Environment(\.colorScheme) private var colorScheme
    public let kind: MarginMN4IconKind
    public var size: CGFloat
    public var lineWidth: CGFloat

    public init(kind: MarginMN4IconKind, size: CGFloat = 17.5, lineWidth: CGFloat = 1.62) {
        self.kind = kind
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        let isDarkScheme = (colorScheme == .dark)
        let selectionFillColor = MarginTokens.palette(for: isDarkScheme ? .darkBlack : .lightWhite).selectionCheckBlue.color
        let pureWhiteColor = MarginTokens.onAccentForeground.color

        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            switch kind {
            case .gridView:
                // Official `thumbnail@2x.png`: nine square thumbnail cells.
                // `shelf` is the separate library-home building, not this view toggle.
                let cell = min(w, h) * 0.19
                let thumbnailStroke = StrokeStyle(lineWidth: max(0.85, lineWidth * 0.78), lineJoin: .miter)
                for row in 0..<3 {
                    for col in 0..<3 {
                        let centerX = w * (0.22 + CGFloat(col) * 0.28)
                        let centerY = h * (0.22 + CGFloat(row) * 0.28)
                        let rect = CGRect(x: centerX - cell * 0.5, y: centerY - cell * 0.5, width: cell, height: cell)
                        ctx.stroke(Path(rect), with: .foreground, style: thumbnailStroke)
                    }
                }

            case .colorPalette:
                // Fallback for the native color@2x palette: preserve its circular
                // canvas, five paint wells and lower thumb hole in every theme.
                var drawing = ctx
                drawing.scaleBy(x: w / 44, y: h / 44)
                var paletteShape = Path(ellipseIn: CGRect(x: 4, y: 4, width: 36, height: 36))
                let wells = [
                    CGPoint(x: 22, y: 10.3),
                    CGPoint(x: 13.7, y: 13.7),
                    CGPoint(x: 30.3, y: 13.7),
                    CGPoint(x: 10.3, y: 22),
                    CGPoint(x: 33.7, y: 22)
                ]
                for center in wells {
                    paletteShape.addEllipse(in: CGRect(x: center.x - 3.1, y: center.y - 3.1, width: 6.2, height: 6.2))
                }
                paletteShape.addEllipse(in: CGRect(x: 17.5, y: 29.7, width: 7.3, height: 6.6))
                drawing.fill(paletteShape, with: .foreground, style: FillStyle(eoFill: true))

            case .listView:
                // Official `shelflist@2x.png`: three square bullets and horizontal bars.
                var lines = Path()
                let sq = max(2.3, w * 0.155)
                for yf in [0.23, 0.50, 0.77] {
                    let sqRect = CGRect(x: w * 0.185 - sq * 0.5, y: h * yf - sq * 0.5, width: sq, height: sq)
                    ctx.fill(Path(sqRect), with: .foreground)
                    lines.move(to: CGPoint(x: w * 0.365, y: h * yf))
                    lines.addLine(to: CGPoint(x: w * 0.875, y: h * yf))
                }
                ctx.stroke(lines, with: .foreground, style: stroke)

            case .menuBars:
                // Official `menu@2x.png`: three equal bars, with no list bullets.
                var bars = Path()
                for yf in [0.262, 0.493, 0.723] {
                    bars.move(to: CGPoint(x: w * 0.10, y: h * yf))
                    bars.addLine(to: CGPoint(x: w * 0.887, y: h * yf))
                }
                ctx.stroke(bars, with: .foreground, style: stroke)

            case .sortArrows:
                // Official `sort@2x.png`: left vertical downward arrow `↓` + right 3 decreasing horizontal bars
                var p = Path()
                let arrowX = w * 0.255
                p.move(to: CGPoint(x: arrowX, y: h * 0.18))
                p.addLine(to: CGPoint(x: arrowX, y: h * 0.82))
                p.move(to: CGPoint(x: w * 0.13, y: h * 0.67))
                p.addLine(to: CGPoint(x: arrowX, y: h * 0.82))
                p.addLine(to: CGPoint(x: w * 0.38, y: h * 0.67))

                // Top long, middle medium, bottom short horizontal bars
                p.move(to: CGPoint(x: w * 0.49, y: h * 0.24))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.24))
                p.move(to: CGPoint(x: w * 0.49, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.77, y: h * 0.50))
                p.move(to: CGPoint(x: w * 0.49, y: h * 0.76))
                p.addLine(to: CGPoint(x: w * 0.65, y: h * 0.76))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .filterFunnel:
                // Official `filterline@2x.png`: tapered filter funnel with beveled spout
                var p = Path()
                p.move(to: CGPoint(x: w * 0.13, y: h * 0.17))
                p.addLine(to: CGPoint(x: w * 0.87, y: h * 0.17))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.74))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.50))
                p.closeSubpath()
                ctx.stroke(p, with: .foreground, style: stroke)

            case .importDocument:
                // Official `addfile@2x.png`: dog-eared vertical document page + centered bold `+`
                let l = w * 0.18
                let r = w * 0.82
                let t = h * 0.10
                let b = h * 0.90
                let cr = max(1.8, w * 0.11)
                let fold = w * 0.22

                var page = Path()
                page.move(to: CGPoint(x: l + cr, y: t))
                page.addLine(to: CGPoint(x: r - fold, y: t))
                page.addLine(to: CGPoint(x: r, y: t + fold))
                page.addLine(to: CGPoint(x: r, y: b - cr))
                page.addQuadCurve(to: CGPoint(x: r - cr, y: b), control: CGPoint(x: r, y: b))
                page.addLine(to: CGPoint(x: l + cr, y: b))
                page.addQuadCurve(to: CGPoint(x: l, y: b - cr), control: CGPoint(x: l, y: b))
                page.addLine(to: CGPoint(x: l, y: t + cr))
                page.addQuadCurve(to: CGPoint(x: l + cr, y: t), control: CGPoint(x: l, y: t))
                page.closeSubpath()
                ctx.stroke(page, with: .foreground, style: stroke)

                var crease = Path()
                crease.move(to: CGPoint(x: r - fold, y: t + 0.3))
                crease.addLine(to: CGPoint(x: r - fold, y: t + fold - 1.0))
                crease.addQuadCurve(
                    to: CGPoint(x: r - fold + 1.0, y: t + fold),
                    control: CGPoint(x: r - fold, y: t + fold)
                )
                crease.addLine(to: CGPoint(x: r - 0.3, y: t + fold))
                ctx.stroke(
                    crease,
                    with: .foreground,
                    style: StrokeStyle(lineWidth: max(1.0, lineWidth * 0.84), lineCap: .round, lineJoin: .round)
                )

                var plus = Path()
                let cx = w * 0.50
                let cy = h * 0.57
                let arm = w * 0.145
                plus.move(to: CGPoint(x: cx - arm, y: cy))
                plus.addLine(to: CGPoint(x: cx + arm, y: cy))
                plus.move(to: CGPoint(x: cx, y: cy - arm))
                plus.addLine(to: CGPoint(x: cx, y: cy + arm))
                ctx.stroke(plus, with: .foreground, style: stroke)

            case .exportShare:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.28, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.18, y: h * 0.42))
                p.addQuadCurve(to: CGPoint(x: w * 0.14, y: h * 0.48), control: CGPoint(x: w * 0.14, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.82))
                p.addQuadCurve(to: CGPoint(x: w * 0.20, y: h * 0.88), control: CGPoint(x: w * 0.14, y: h * 0.88))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.88))
                p.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.82), control: CGPoint(x: w * 0.86, y: h * 0.88))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.48))
                p.addQuadCurve(to: CGPoint(x: w * 0.82, y: h * 0.42), control: CGPoint(x: w * 0.86, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.42))
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.64))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.12))
                p.move(to: CGPoint(x: w * 0.33, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.11))
                p.addLine(to: CGPoint(x: w * 0.67, y: h * 0.28))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .plus:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.82))
                p.move(to: CGPoint(x: w * 0.18, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.50))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .minus:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.20, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .closeCross:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.23, y: h * 0.23))
                p.addLine(to: CGPoint(x: w * 0.77, y: h * 0.77))
                p.move(to: CGPoint(x: w * 0.77, y: h * 0.23))
                p.addLine(to: CGPoint(x: w * 0.23, y: h * 0.77))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .checkmark:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.19, y: h * 0.52))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.75))
                p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.26))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .selectionCircleOff, .selectionCircleOn:
                // The large official ImageSelectedOff/On assets share one optical frame.
                // Off has two ring contours and a hollow, square-ended check; On fills
                // the same check and retains a white rim around the selection blue.
                let outerRingRect = CGRect(x: w * 0.06, y: h * 0.06, width: w * 0.88, height: h * 0.88)
                let innerRingRect = CGRect(x: w * 0.11, y: h * 0.11, width: w * 0.78, height: h * 0.78)
                let contourWidth = max(0.35, min(w, h) * 0.012)
                let contourStyle = StrokeStyle(lineWidth: contourWidth, lineCap: .butt, lineJoin: .miter)
                let outerRing = Path(ellipseIn: outerRingRect)
                let innerRing = Path(ellipseIn: innerRingRect)

                var check = Path()
                check.move(to: CGPoint(x: w * 0.205, y: h * 0.52))
                check.addLine(to: CGPoint(x: w * 0.25, y: h * 0.475))
                check.addLine(to: CGPoint(x: w * 0.405, y: h * 0.63))
                check.addLine(to: CGPoint(x: w * 0.75, y: h * 0.285))
                check.addLine(to: CGPoint(x: w * 0.795, y: h * 0.33))
                check.addLine(to: CGPoint(x: w * 0.405, y: h * 0.72))
                check.closeSubpath()

                if kind == .selectionCircleOn {
                    ctx.fill(outerRing, with: .color(pureWhiteColor))
                    ctx.fill(innerRing, with: .color(selectionFillColor))
                    ctx.stroke(outerRing, with: .foreground, style: contourStyle)
                    ctx.fill(check, with: .color(pureWhiteColor))
                } else {
                    // Keep the hollow regions transparent so the caller's surface and
                    // foreground remain correct on all five themes and cover images.
                    ctx.stroke(outerRing, with: .foreground, style: contourStyle)
                    ctx.stroke(innerRing, with: .foreground, style: contourStyle)
                    ctx.stroke(check, with: .foreground, style: contourStyle)
                }

            case .ellipsis:
                let dotR = max(1.25, w * 0.082)
                for xf in [0.23, 0.50, 0.77] {
                    ctx.fill(Path(ellipseIn: CGRect(x: w * xf - dotR, y: h * 0.50 - dotR, width: dotR * 2, height: dotR * 2)), with: .foreground)
                }

            case .ellipsisCircle:
                let c = CGRect(x: w * 0.10, y: h * 0.10, width: w * 0.80, height: h * 0.80)
                ctx.stroke(Path(ellipseIn: c), with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.94))
                let dotR = max(1.08, w * 0.068)
                for xf in [0.32, 0.50, 0.68] {
                    ctx.fill(Path(ellipseIn: CGRect(x: w * xf - dotR, y: h * 0.50 - dotR, width: dotR * 2, height: dotR * 2)), with: .foreground)
                }

            case .chevronLeft:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.64, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.32, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.64, y: h * 0.80))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .chevronRight:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.36, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.36, y: h * 0.80))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .chevronUp:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.20, y: h * 0.64))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.32))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.64))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .chevronDown:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.20, y: h * 0.36))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.68))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.36))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .documentSearch:
                // Document-local find has a page silhouette as well as a lens;
                // the global search glyph remains a standalone magnifier.
                var page = Path()
                page.move(to: CGPoint(x: w * 0.65, y: h * 0.52))
                page.addLine(to: CGPoint(x: w * 0.65, y: h * 0.14))
                page.addQuadCurve(to: CGPoint(x: w * 0.59, y: h * 0.08), control: CGPoint(x: w * 0.65, y: h * 0.08))
                page.addLine(to: CGPoint(x: w * 0.20, y: h * 0.08))
                page.addQuadCurve(to: CGPoint(x: w * 0.14, y: h * 0.14), control: CGPoint(x: w * 0.14, y: h * 0.08))
                page.addLine(to: CGPoint(x: w * 0.14, y: h * 0.79))
                page.addQuadCurve(to: CGPoint(x: w * 0.20, y: h * 0.85), control: CGPoint(x: w * 0.14, y: h * 0.85))
                page.addLine(to: CGPoint(x: w * 0.40, y: h * 0.85))
                ctx.stroke(page, with: .foreground, style: stroke)
                var rules = Path()
                for y in [0.25, 0.39, 0.53] {
                    rules.move(to: CGPoint(x: w * 0.25, y: h * y))
                    rules.addLine(to: CGPoint(x: w * 0.54, y: h * y))
                }
                ctx.stroke(rules, with: .foreground, style: stroke)
                let lens = CGRect(x: w * 0.43, y: h * 0.56, width: w * 0.34, height: h * 0.34)
                ctx.stroke(Path(ellipseIn: lens), with: .foreground, style: stroke)
                var handle = Path()
                handle.move(to: CGPoint(x: w * 0.73, y: h * 0.85))
                handle.addLine(to: CGPoint(x: w * 0.88, y: h * 0.98))
                ctx.stroke(handle, with: .foreground, style: stroke)

            case .readerContents:
                // The finder TOC segment is an open book, distinct from the
                // closed bookmark-cover book used to reveal the whole finder.
                var book = Path()
                book.move(to: CGPoint(x: w * 0.50, y: h * 0.23))
                book.addQuadCurve(to: CGPoint(x: w * 0.10, y: h * 0.20), control: CGPoint(x: w * 0.30, y: h * 0.12))
                book.addLine(to: CGPoint(x: w * 0.10, y: h * 0.80))
                book.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.85), control: CGPoint(x: w * 0.30, y: h * 0.72))
                book.addQuadCurve(to: CGPoint(x: w * 0.90, y: h * 0.80), control: CGPoint(x: w * 0.70, y: h * 0.72))
                book.addLine(to: CGPoint(x: w * 0.90, y: h * 0.20))
                book.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.23), control: CGPoint(x: w * 0.70, y: h * 0.12))
                book.closeSubpath()
                book.move(to: CGPoint(x: w * 0.50, y: h * 0.23))
                book.addLine(to: CGPoint(x: w * 0.50, y: h * 0.85))
                ctx.stroke(book, with: .foreground, style: stroke)

            case .search:
                // Official `search36@2x.png`
                let r = w * 0.30
                let cx = w * 0.43, cy = h * 0.43
                ctx.stroke(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)), with: .foreground, style: stroke)
                var handle = Path()
                handle.move(to: CGPoint(x: cx + r * 0.72, y: cy + r * 0.72))
                handle.addLine(to: CGPoint(x: w * 0.87, y: h * 0.87))
                ctx.stroke(handle, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 1.12, lineCap: .round))

            case .bookmark, .bookmarkFilled:
                var p = Path()
                let l = w * 0.24, r = w * 0.76, t = h * 0.14, b = h * 0.86
                p.move(to: CGPoint(x: l, y: t + 2))
                p.addQuadCurve(to: CGPoint(x: l + 2, y: t), control: CGPoint(x: l, y: t))
                p.addLine(to: CGPoint(x: r - 2, y: t))
                p.addQuadCurve(to: CGPoint(x: r, y: t + 2), control: CGPoint(x: r, y: t))
                p.addLine(to: CGPoint(x: r, y: b))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.66))
                p.addLine(to: CGPoint(x: l, y: b))
                p.closeSubpath()
                if kind == .bookmarkFilled {
                    ctx.fill(p, with: .foreground)
                } else {
                    ctx.stroke(p, with: .foreground, style: stroke)
                }

            case .pin:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.32, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.18))
                p.move(to: CGPoint(x: w * 0.38, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.52))
                p.addLine(to: CGPoint(x: w * 0.22, y: h * 0.60))
                p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.60))
                p.addLine(to: CGPoint(x: w * 0.66, y: h * 0.52))
                p.addLine(to: CGPoint(x: w * 0.62, y: h * 0.18))
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.60))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.88))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .star:
                var p = Path()
                let cx = w * 0.50, cy = h * 0.52
                let outer = min(w, h) * 0.40
                let inner = outer * 0.42
                for i in 0..<10 {
                    let angle = Double(i) * (.pi / 5.0) - (.pi / 2.0)
                    let rad = (i % 2 == 0) ? outer : inner
                    let pt = CGPoint(x: cx + CGFloat(cos(angle)) * rad, y: cy + CGFloat(sin(angle)) * rad)
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                p.closeSubpath()
                ctx.stroke(p, with: .foreground, style: stroke)

            case .infoCircle:
                let c = CGRect(x: w * 0.12, y: h * 0.12, width: w * 0.76, height: h * 0.76)
                ctx.stroke(Path(ellipseIn: c), with: .foreground, style: stroke)
                let dotR = max(1.15, w * 0.068)
                let dot = CGRect(x: w * 0.50 - dotR, y: h * 0.31 - dotR, width: dotR * 2, height: dotR * 2)
                ctx.fill(Path(ellipseIn: dot), with: .foreground)
                var stem = Path()
                stem.move(to: CGPoint(x: w * 0.50, y: h * 0.46))
                stem.addLine(to: CGPoint(x: w * 0.50, y: h * 0.71))
                ctx.stroke(stem, with: .foreground, style: stroke)

            case .helpMark:
                // Official `helpmark@2x.png`: a bare, bold question hook with a separate dot.
                var hook = Path()
                hook.move(to: CGPoint(x: w * 0.315, y: h * 0.30))
                hook.addCurve(
                    to: CGPoint(x: w * 0.50, y: h * 0.165),
                    control1: CGPoint(x: w * 0.315, y: h * 0.20),
                    control2: CGPoint(x: w * 0.395, y: h * 0.165)
                )
                hook.addCurve(
                    to: CGPoint(x: w * 0.685, y: h * 0.30),
                    control1: CGPoint(x: w * 0.605, y: h * 0.165),
                    control2: CGPoint(x: w * 0.685, y: h * 0.205)
                )
                hook.addCurve(
                    to: CGPoint(x: w * 0.585, y: h * 0.445),
                    control1: CGPoint(x: w * 0.685, y: h * 0.37),
                    control2: CGPoint(x: w * 0.64, y: h * 0.405)
                )
                hook.addCurve(
                    to: CGPoint(x: w * 0.482, y: h * 0.56),
                    control1: CGPoint(x: w * 0.52, y: h * 0.49),
                    control2: CGPoint(x: w * 0.482, y: h * 0.51)
                )
                // Retain the shared optical resolver while matching this asset's heavier ink.
                let helpStroke = StrokeStyle(lineWidth: lineWidth * 1.75, lineCap: .round, lineJoin: .round)
                ctx.stroke(hook, with: .foreground, style: helpStroke)
                let dotRadius = min(w, h) * 0.09
                let dot = CGRect(
                    x: w * 0.482 - dotRadius, y: h * 0.815 - dotRadius,
                    width: dotRadius * 2, height: dotRadius * 2
                )
                ctx.fill(Path(ellipseIn: dot), with: .foreground)

            case .refresh:
                let rc = CGPoint(x: w * 0.50, y: h * 0.50)
                let rr = w * 0.34
                let sRad = 45.0 * Double.pi / 180.0
                let eRad = 320.0 * Double.pi / 180.0
                var p = Path()
                for i in 0...28 {
                    let th = sRad + (eRad - sRad) * (Double(i) / 28.0)
                    let pt = CGPoint(x: rc.x + CGFloat(cos(th)) * rr, y: rc.y + CGFloat(sin(th)) * rr)
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                ctx.stroke(p, with: .foreground, style: stroke)
                let rTip = CGPoint(x: rc.x + CGFloat(cos(eRad)) * rr, y: rc.y + CGFloat(sin(eRad)) * rr)
                let rtx = CGFloat(-sin(eRad)), rty = CGFloat(cos(eRad))
                let rnx = CGFloat(cos(eRad)), rny = CGFloat(sin(eRad))
                let rWing = max(2.4, w * 0.18)
                var arr = Path()
                arr.move(to: CGPoint(x: rTip.x - rWing * (0.78 * rtx - 0.62 * rnx), y: rTip.y - rWing * (0.78 * rty - 0.62 * rny)))
                arr.addLine(to: rTip)
                arr.addLine(to: CGPoint(x: rTip.x - rWing * (0.78 * rtx + 0.62 * rnx), y: rTip.y - rWing * (0.78 * rty + 0.62 * rny)))
                ctx.stroke(arr, with: .foreground, style: stroke)

            case .play:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.28, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.82))
                p.closeSubpath()
                ctx.stroke(p, with: .foreground, style: stroke)

            case .renamePencil:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.16, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.59))
                p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.15))
                p.addLine(to: CGPoint(x: w * 0.85, y: h * 0.32))
                p.addLine(to: CGPoint(x: w * 0.41, y: h * 0.76))
                p.closeSubpath()
                p.move(to: CGPoint(x: w * 0.57, y: h * 0.26))
                p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.43))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .inkPen:
                // Official `pen-line@2x.png`: crisp fountain pen nib silhouette + breather hole & slit + ferrule band + barrel
                var nib = Path()
                let tip = CGPoint(x: w * 0.14, y: h * 0.86)
                nib.move(to: tip)
                nib.addLine(to: CGPoint(x: w * 0.24, y: h * 0.50))
                nib.addLine(to: CGPoint(x: w * 0.36, y: h * 0.44))
                nib.addLine(to: CGPoint(x: w * 0.56, y: h * 0.64))
                nib.addLine(to: CGPoint(x: w * 0.50, y: h * 0.76))
                nib.closeSubpath()
                ctx.stroke(nib, with: .foreground, style: stroke)

                // Breather hole & slit running cleanly to nib point
                let holeCenter = CGPoint(x: w * 0.34, y: h * 0.66)
                let holeR = max(1.15, w * 0.062)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: holeCenter.x - holeR, y: holeCenter.y - holeR, width: holeR * 2, height: holeR * 2)),
                    with: .foreground
                )
                var slit = Path()
                slit.move(to: tip)
                slit.addLine(to: holeCenter)
                ctx.stroke(slit, with: .foreground, style: StrokeStyle(lineWidth: max(1.05, lineWidth * 0.80), lineCap: .round))

                // Upper barrel + collar ferrule ring
                var barrel = Path()
                barrel.move(to: CGPoint(x: w * 0.36, y: h * 0.44))
                barrel.addLine(to: CGPoint(x: w * 0.66, y: h * 0.14))
                barrel.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.34), control: CGPoint(x: w * 0.83, y: h * 0.17))
                barrel.addLine(to: CGPoint(x: w * 0.56, y: h * 0.64))

                barrel.move(to: CGPoint(x: w * 0.42, y: h * 0.38))
                barrel.addLine(to: CGPoint(x: w * 0.62, y: h * 0.58))
                ctx.stroke(barrel, with: .foreground, style: stroke)

            case .highlighter:
                // Official `highlighter-line@2x.png` / `waterpen@2x.png`: wide angled marker barrel + beveled chisel nib + stroke bar
                var bodyPath = Path()
                bodyPath.move(to: CGPoint(x: w * 0.32, y: h * 0.44))
                bodyPath.addLine(to: CGPoint(x: w * 0.64, y: h * 0.12))
                bodyPath.addLine(to: CGPoint(x: w * 0.86, y: h * 0.34))
                bodyPath.addLine(to: CGPoint(x: w * 0.54, y: h * 0.66))
                bodyPath.closeSubpath()

                bodyPath.move(to: CGPoint(x: w * 0.39, y: h * 0.37))
                bodyPath.addLine(to: CGPoint(x: w * 0.61, y: h * 0.59))
                ctx.stroke(bodyPath, with: .foreground, style: stroke)

                // Asymmetric beveled chisel tip
                var chisel = Path()
                chisel.move(to: CGPoint(x: w * 0.35, y: h * 0.47))
                chisel.addLine(to: CGPoint(x: w * 0.16, y: h * 0.68))
                chisel.addLine(to: CGPoint(x: w * 0.27, y: h * 0.81))
                chisel.addLine(to: CGPoint(x: w * 0.51, y: h * 0.63))
                ctx.stroke(chisel, with: .foreground, style: stroke)

                // Crisp highlight underline mark
                var mark = Path()
                mark.move(to: CGPoint(x: w * 0.16, y: h * 0.88))
                mark.addLine(to: CGPoint(x: w * 0.64, y: h * 0.88))
                ctx.stroke(mark, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 1.06, lineCap: .round))

            case .eraser:
                // Official `eraser-line@2x.png`: bold angled two-segment rounded eraser + subtle sleeve tint + clean baseline
                let center = CGPoint(x: w * 0.48, y: h * 0.47)
                let ew = w * 0.38
                let eh = h * 0.66
                let localAll = CGRect(x: -ew * 0.5, y: -eh * 0.5, width: ew, height: eh)
                let localSleeve = CGRect(x: -ew * 0.5, y: -eh * 0.5, width: ew, height: eh * 0.52)

                var rotCtx = ctx
                rotCtx.translateBy(x: center.x, y: center.y)
                rotCtx.rotate(by: .degrees(45))

                var sleeveFillCtx = rotCtx
                sleeveFillCtx.opacity = 0.22
                sleeveFillCtx.fill(Path(roundedRect: localSleeve, cornerRadius: 2.2), with: .foreground)

                rotCtx.stroke(Path(roundedRect: localAll, cornerRadius: max(2.2, w * 0.13)), with: .foreground, style: stroke)

                var seam = Path()
                seam.move(to: CGPoint(x: localAll.minX, y: localAll.minY + eh * 0.52))
                seam.addLine(to: CGPoint(x: localAll.maxX, y: localAll.minY + eh * 0.52))
                rotCtx.stroke(seam, with: .foreground, style: stroke)

                var baseLine = Path()
                baseLine.move(to: CGPoint(x: w * 0.38, y: h * 0.86))
                baseLine.addLine(to: CGPoint(x: w * 0.86, y: h * 0.86))
                ctx.stroke(baseLine, with: .foreground, style: stroke)

            case .handPan:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.30, y: h * 0.56))
                p.addLine(to: CGPoint(x: w * 0.30, y: h * 0.26))
                p.move(to: CGPoint(x: w * 0.44, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.16))
                p.move(to: CGPoint(x: w * 0.58, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.20))
                p.move(to: CGPoint(x: w * 0.72, y: h * 0.56))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.30))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.68))
                p.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.86), control: CGPoint(x: w * 0.72, y: h * 0.86))
                p.addQuadCurve(to: CGPoint(x: w * 0.24, y: h * 0.66), control: CGPoint(x: w * 0.28, y: h * 0.86))
                p.addLine(to: CGPoint(x: w * 0.18, y: h * 0.52))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .textCursor:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.32, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.18))
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.82))
                p.move(to: CGPoint(x: w * 0.32, y: h * 0.82))
                p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.82))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .marqueeSelect:
                // Official `rectangle_select@2x.png`: four solid square handles,
                // with straight edges separated from the handles by narrow gaps.
                let rect = CGRect(x: w * 0.14, y: h * 0.16, width: w * 0.72, height: h * 0.68)
                let handle = min(w, h) * 0.14
                let edgeInset = handle * 0.5 + min(w, h) * 0.035
                var edges = Path()
                edges.move(to: CGPoint(x: rect.minX + edgeInset, y: rect.minY))
                edges.addLine(to: CGPoint(x: rect.maxX - edgeInset, y: rect.minY))
                edges.move(to: CGPoint(x: rect.minX + edgeInset, y: rect.maxY))
                edges.addLine(to: CGPoint(x: rect.maxX - edgeInset, y: rect.maxY))
                edges.move(to: CGPoint(x: rect.minX, y: rect.minY + edgeInset))
                edges.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - edgeInset))
                edges.move(to: CGPoint(x: rect.maxX, y: rect.minY + edgeInset))
                edges.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - edgeInset))
                ctx.stroke(
                    edges, with: .foreground,
                    style: StrokeStyle(lineWidth: max(0.85, lineWidth * 0.72), lineCap: .butt)
                )
                for x in [rect.minX, rect.maxX] {
                    for y in [rect.minY, rect.maxY] {
                        let corner = CGRect(x: x - handle * 0.5, y: y - handle * 0.5, width: handle, height: handle)
                        ctx.fill(Path(corner), with: .foreground)
                    }
                }

            case .lassoSelect:
                // Official `lasso50@2x.png`: continuous tilted loop, left knot and
                // short downward tail. `lasso-line` is a distinct right-knot asset.
                let fineStroke = StrokeStyle(lineWidth: max(0.85, lineWidth * 0.72), lineCap: .round, lineJoin: .round)
                var loopContext = ctx
                loopContext.translateBy(x: w * 0.50, y: h * 0.43)
                loopContext.rotate(by: .degrees(-16))
                let loopRect = CGRect(x: -w * 0.39, y: -h * 0.20, width: w * 0.78, height: h * 0.40)
                loopContext.stroke(Path(ellipseIn: loopRect), with: .foreground, style: fineStroke)

                let knot = CGRect(x: w * 0.21, y: h * 0.59, width: w * 0.17, height: h * 0.14)
                ctx.stroke(Path(ellipseIn: knot), with: .foreground, style: fineStroke)
                var tail = Path()
                tail.move(to: CGPoint(x: w * 0.32, y: h * 0.68))
                tail.addQuadCurve(
                    to: CGPoint(x: w * 0.25, y: h * 0.87),
                    control: CGPoint(x: w * 0.33, y: h * 0.78)
                )
                ctx.stroke(tail, with: .foreground, style: fineStroke)

            case .cropTrim:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.28, y: h * 0.12))
                p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.72))
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.88))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .copyClip:
                let front = CGRect(x: w * 0.30, y: h * 0.30, width: w * 0.54, height: h * 0.56)
                ctx.stroke(Path(roundedRect: front, cornerRadius: 2.0), with: .foreground, style: stroke)
                var back = Path()
                back.move(to: CGPoint(x: w * 0.24, y: h * 0.68))
                back.addLine(to: CGPoint(x: w * 0.16, y: h * 0.68))
                back.addLine(to: CGPoint(x: w * 0.16, y: h * 0.16))
                back.addLine(to: CGPoint(x: w * 0.66, y: h * 0.16))
                back.addLine(to: CGPoint(x: w * 0.66, y: h * 0.24))
                ctx.stroke(back, with: .foreground, style: stroke)

            case .setAsTitle:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.22, y: h * 0.22))
                p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.22))
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.22))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.80))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .autoLayout:
                let root = CGRect(x: w * 0.12, y: h * 0.38, width: w * 0.24, height: h * 0.24)
                let top = CGRect(x: w * 0.62, y: h * 0.16, width: w * 0.26, height: h * 0.22)
                let bot = CGRect(x: w * 0.62, y: h * 0.62, width: w * 0.26, height: h * 0.22)
                ctx.stroke(Path(roundedRect: root, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: top, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: bot, cornerRadius: 1.8), with: .foreground, style: stroke)
                var wires = Path()
                wires.move(to: CGPoint(x: root.maxX, y: root.midY))
                wires.addLine(to: CGPoint(x: w * 0.48, y: root.midY))
                wires.move(to: CGPoint(x: w * 0.48, y: top.midY))
                wires.addLine(to: CGPoint(x: w * 0.48, y: bot.midY))
                wires.move(to: CGPoint(x: w * 0.48, y: top.midY))
                wires.addLine(to: CGPoint(x: top.minX, y: top.midY))
                wires.move(to: CGPoint(x: w * 0.48, y: bot.midY))
                wires.addLine(to: CGPoint(x: bot.minX, y: bot.midY))
                ctx.stroke(wires, with: .foreground, style: stroke)

            case .homeHouse:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.48))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.16))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.48))
                p.move(to: CGPoint(x: w * 0.24, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.76, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.76, y: h * 0.42))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .collapseDiagonalArrows:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.16, y: h * 0.16))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.42))
                p.move(to: CGPoint(x: w * 0.22, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.22))

                p.move(to: CGPoint(x: w * 0.84, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.58))
                p.move(to: CGPoint(x: w * 0.78, y: h * 0.58))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.58))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.78))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .singleDocument:
                var p = Path()
                let l = w * 0.20, r = w * 0.80, t = h * 0.12, b = h * 0.88, fold = w * 0.22
                p.move(to: CGPoint(x: l, y: t))
                p.addLine(to: CGPoint(x: r - fold, y: t))
                p.addLine(to: CGPoint(x: r, y: t + fold))
                p.addLine(to: CGPoint(x: r, y: b))
                p.addLine(to: CGPoint(x: l, y: b))
                p.closeSubpath()
                p.move(to: CGPoint(x: r - fold, y: t))
                p.addLine(to: CGPoint(x: r - fold, y: t + fold))
                p.addLine(to: CGPoint(x: r, y: t + fold))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .layoutTreeRight:
                let root = CGRect(x: w * 0.10, y: h * 0.38, width: w * 0.26, height: h * 0.24)
                let top = CGRect(x: w * 0.62, y: h * 0.16, width: w * 0.28, height: h * 0.20)
                let bot = CGRect(x: w * 0.62, y: h * 0.64, width: w * 0.28, height: h * 0.20)
                ctx.stroke(Path(roundedRect: root, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: top, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: bot, cornerRadius: 1.8), with: .foreground, style: stroke)
                var wires = Path()
                wires.move(to: CGPoint(x: root.maxX, y: root.midY))
                wires.addCurve(to: CGPoint(x: top.minX, y: top.midY), control1: CGPoint(x: w * 0.50, y: root.midY), control2: CGPoint(x: w * 0.48, y: top.midY))
                wires.move(to: CGPoint(x: root.maxX, y: root.midY))
                wires.addCurve(to: CGPoint(x: bot.minX, y: bot.midY), control1: CGPoint(x: w * 0.50, y: root.midY), control2: CGPoint(x: w * 0.48, y: bot.midY))
                ctx.stroke(wires, with: .foreground, style: stroke)

            case .layoutFramework:
                let outer = CGRect(x: w * 0.12, y: h * 0.16, width: w * 0.76, height: h * 0.68)
                ctx.stroke(Path(roundedRect: outer, cornerRadius: 2.2), with: .foreground, style: stroke)
                var inner = Path()
                inner.move(to: CGPoint(x: w * 0.38, y: outer.minY))
                inner.addLine(to: CGPoint(x: w * 0.38, y: outer.maxY))
                inner.move(to: CGPoint(x: w * 0.38, y: h * 0.50))
                inner.addLine(to: CGPoint(x: outer.maxX, y: h * 0.50))
                ctx.stroke(inner, with: .foreground, style: stroke)

            case .layoutTreeDown:
                let root = CGRect(x: w * 0.34, y: h * 0.12, width: w * 0.32, height: h * 0.22)
                let leftC = CGRect(x: w * 0.12, y: h * 0.64, width: w * 0.30, height: h * 0.22)
                let rightC = CGRect(x: w * 0.58, y: h * 0.64, width: w * 0.30, height: h * 0.22)
                ctx.stroke(Path(roundedRect: root, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: leftC, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: rightC, cornerRadius: 1.8), with: .foreground, style: stroke)
                var wires = Path()
                wires.move(to: CGPoint(x: root.midX, y: root.maxY))
                wires.addLine(to: CGPoint(x: root.midX, y: h * 0.48))
                wires.move(to: CGPoint(x: leftC.midX, y: h * 0.48))
                wires.addLine(to: CGPoint(x: rightC.midX, y: h * 0.48))
                wires.move(to: CGPoint(x: leftC.midX, y: h * 0.48))
                wires.addLine(to: CGPoint(x: leftC.midX, y: leftC.minY))
                wires.move(to: CGPoint(x: rightC.midX, y: h * 0.48))
                wires.addLine(to: CGPoint(x: rightC.midX, y: rightC.minY))
                ctx.stroke(wires, with: .foreground, style: stroke)

            case .layoutRadial:
                let c = CGRect(x: w * 0.36, y: h * 0.36, width: w * 0.28, height: h * 0.28)
                ctx.stroke(Path(ellipseIn: c), with: .foreground, style: stroke)
                var rays = Path()
                for (dx, dy): (CGFloat, CGFloat) in [(0.16, 0.20), (0.84, 0.20), (0.16, 0.80), (0.84, 0.80)] {
                    let dotR = max(1.5, w * 0.095)
                    ctx.stroke(Path(ellipseIn: CGRect(x: w * dx - dotR, y: h * dy - dotR, width: dotR * 2, height: dotR * 2)), with: .foreground, style: stroke)
                    let sx = w * 0.50 + (dx < 0.5 ? -w * 0.12 : w * 0.12)
                    let sy = h * 0.50 + (dy < 0.5 ? -h * 0.12 : h * 0.12)
                    let ex = w * dx + (dx < 0.5 ? dotR : -dotR)
                    let ey = h * dy + (dy < 0.5 ? dotR : -dotR)
                    rays.move(to: CGPoint(x: sx, y: sy))
                    rays.addLine(to: CGPoint(x: ex, y: ey))
                }
                ctx.stroke(rays, with: .foreground, style: stroke)

            case .layoutFreeform:
                let a = CGRect(x: w * 0.12, y: h * 0.18, width: w * 0.34, height: h * 0.24)
                let b = CGRect(x: w * 0.52, y: h * 0.48, width: w * 0.36, height: h * 0.26)
                let d = CGRect(x: w * 0.18, y: h * 0.62, width: w * 0.24, height: h * 0.20)
                ctx.stroke(Path(roundedRect: a, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: b, cornerRadius: 1.8), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: d, cornerRadius: 1.8), with: .foreground, style: stroke)

            case .shapeRect:
                let r = CGRect(x: w * 0.16, y: h * 0.22, width: w * 0.68, height: h * 0.56)
                ctx.stroke(Path(roundedRect: r, cornerRadius: 2.0), with: .foreground, style: stroke)

            case .shapeArrow:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.18, y: h * 0.82))
                p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.18))
                p.move(to: CGPoint(x: w * 0.54, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.46))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .extendMargin:
                let page = CGRect(x: w * 0.12, y: h * 0.16, width: w * 0.46, height: h * 0.68)
                ctx.stroke(Path(roundedRect: page, cornerRadius: 2.0), with: .foreground, style: stroke)
                var ext = Path()
                ext.move(to: CGPoint(x: w * 0.64, y: h * 0.50))
                ext.addLine(to: CGPoint(x: w * 0.88, y: h * 0.50))
                ext.move(to: CGPoint(x: w * 0.76, y: h * 0.36))
                ext.addLine(to: CGPoint(x: w * 0.88, y: h * 0.50))
                ext.addLine(to: CGPoint(x: w * 0.76, y: h * 0.64))
                ctx.stroke(ext, with: .foreground, style: stroke)

            case .commandKey:
                let c = CGRect(x: w * 0.34, y: h * 0.34, width: w * 0.32, height: h * 0.32)
                ctx.stroke(Path(c), with: .foreground, style: stroke)
                let lr = w * 0.11
                for (lx, ly): (CGFloat, CGFloat) in [(0.23, 0.23), (0.77, 0.23), (0.23, 0.77), (0.77, 0.77)] {
                    ctx.stroke(Path(ellipseIn: CGRect(x: w * lx - lr, y: h * ly - lr, width: lr * 2, height: lr * 2)), with: .foreground, style: stroke)
                }

            case .imagePhoto:
                let frame = CGRect(x: w * 0.12, y: h * 0.18, width: w * 0.76, height: h * 0.64)
                ctx.stroke(Path(roundedRect: frame, cornerRadius: 2.2), with: .foreground, style: stroke)
                let sun = CGRect(x: w * 0.26, y: h * 0.30, width: w * 0.13, height: h * 0.13)
                ctx.fill(Path(ellipseIn: sun), with: .foreground)
                var mtn = Path()
                mtn.move(to: CGPoint(x: frame.minX + 1.5, y: frame.maxY - 2.0))
                mtn.addLine(to: CGPoint(x: w * 0.42, y: h * 0.52))
                mtn.addLine(to: CGPoint(x: w * 0.58, y: h * 0.66))
                mtn.addLine(to: CGPoint(x: w * 0.70, y: h * 0.56))
                mtn.addLine(to: CGPoint(x: frame.maxX - 1.5, y: frame.maxY - 2.0))
                ctx.stroke(mtn, with: .foreground, style: stroke)

            case .fillBorderAndFill:
                let r = CGRect(x: w * 0.16, y: h * 0.22, width: w * 0.68, height: h * 0.56)
                var sub = ctx
                sub.opacity = 0.28
                sub.fill(Path(roundedRect: r, cornerRadius: 2.0), with: .foreground)
                ctx.stroke(Path(roundedRect: r, cornerRadius: 2.0), with: .foreground, style: stroke)

            case .fillOnly:
                let r = CGRect(x: w * 0.16, y: h * 0.22, width: w * 0.68, height: h * 0.56)
                var sub = ctx
                sub.opacity = 0.56
                sub.fill(Path(roundedRect: r, cornerRadius: 2.2), with: .foreground)

            case .borderOnly:
                let r = CGRect(x: w * 0.16, y: h * 0.22, width: w * 0.68, height: h * 0.56)
                ctx.stroke(Path(roundedRect: r, cornerRadius: 2.0), with: .foreground, style: stroke)

            default:
                let c = CGRect(x: w * 0.20, y: h * 0.20, width: w * 0.60, height: h * 0.60)
                ctx.stroke(Path(ellipseIn: c), with: .foreground, style: stroke)
            }
        }
        .frame(width: size, height: size)
    }
}
