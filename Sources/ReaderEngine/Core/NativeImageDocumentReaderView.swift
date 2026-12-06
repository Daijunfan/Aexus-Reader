import SwiftUI
import AppKit
import Combine
import Vision
import ImageIO
import MarginCore

private struct NativeDecodedReaderImage: @unchecked Sendable {
    let image: CGImage
    let pageIndex: Int
    let pageCount: Int
    let version: NativeReaderSourceVersion?
    let source: NativeReaderLoadedSource
}

/// CGImage data is immutable; no NSImage or other AppKit state crosses the worker boundary.
private struct NativeImmutableReaderImage: @unchecked Sendable {
    let image: CGImage
}

/// One geometry model drives the displayed paper, annotation coordinates and native gestures.
private enum NativeImageViewportGeometry {
    static func displaySize(image: CGSize, viewport: CGSize, zoomScale: Double) -> CGSize {
        guard image.width.isFinite, image.height.isFinite,
              image.width > 0, image.height > 0,
              viewport.width.isFinite, viewport.height.isFinite else { return .zero }
        let inset = MarginTokens.Spacing.section
        let availableWidth = max(1, viewport.width - inset * 2)
        let availableHeight = max(1, viewport.height - inset * 2)
        let scale = min(availableWidth / image.width, availableHeight / image.height)
            * CGFloat(ReaderZoomLimits.clamp(zoomScale))
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    static func clampedPan(_ offset: CGSize, displaySize: CGSize, viewport: CGSize) -> CGSize {
        let inset = MarginTokens.Spacing.section
        let limitX = max(0, (displaySize.width - viewport.width) * 0.5 + inset)
        let clampedX = min(limitX, max(-limitX, offset.width.isFinite ? offset.width : 0))
        let overflowY = displaySize.height - (viewport.height - inset * 2)
        if overflowY > 0 {
            // Tall/zoomed images start top-aligned at y = inset so the top header is never clipped.
            let rawY = offset.height.isFinite ? offset.height : 0
            return CGSize(width: clampedX, height: min(0, max(-overflowY, rawY)))
        }
        return CGSize(width: clampedX, height: 0)
    }

    static func originY(displayHeight: CGFloat, viewportHeight: CGFloat, clampedPanY: CGFloat) -> CGFloat {
        let inset = MarginTokens.Spacing.section
        let overflowY = displayHeight - (viewportHeight - inset * 2)
        if overflowY > 0 {
            return inset + clampedPanY
        }
        return (viewportHeight - displayHeight) * 0.5
    }
}

public struct NativeImageDocumentReaderView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public let document: MarginDocument

    @State private var loadedImage: NSImage? = nil
    @State private var sourceReloadToken = UUID()
    @State private var loadedSource: NativeReaderLoadedSource?
    @State private var sourceLoadRequestID = UUID()
    @State private var loadedPageIndex = 0
    @State private var loadedSourceVersion: NativeReaderSourceVersion?
    @State private var isImageLoading = true
    @State private var imageIndexTask: Task<Void, Never>?
    @State private var imageThemeTask: Task<Void, Never>?
    @State private var imageTitleTask: Task<Void, Never>?
    @State private var imageTitleRequestID: UUID?
    @State private var lastPublishedImageDocumentID: String?
    @State private var lastPublishedImageFrame: CGRect = .zero
    @State private var themedDisplayImage: NSImage? = nil
    @State private var themedImageSignature: String = ""
    @State private var panOffset: CGSize = .zero
    @State private var gesturePan: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragStartInImage: CGPoint? = nil
    @State private var dragCurrentInImage: CGPoint? = nil
    @State private var pendingImageCropSelection: CGRect? = nil
    @State private var imageActionBarSize: CGSize = .zero
    @State private var showImageAll16Colors: Bool = false
    @State private var showImageCommentComposer: Bool = false
    @State private var imageDraftComment: String = ""
    @State private var hoveredImageActionKey: String? = nil
    @State private var activePulse: PulseJumpRequest? = nil
    @State private var revealedMaskIDs: Set<String> = []
    @State private var isMarginExtendEnabled: Bool = false

    public init(store: MarginWorkspaceStore, document: MarginDocument) {
        self.store = store
        self.document = document
    }

    private var currentImagePageIndex: Int {
        max(0, document.id == store.activeDocument?.id ? store.activePageIndex : document.currentPage)
    }

    public var body: some View {
        let palette = store.palette
        let paperBg = PDFThemeFilterPipeline.paperBackgroundRGBA(for: store.theme)
        let docExcerpts = store.excerpts.filter {
            $0.documentID == document.id && $0.pageIndex == loadedPageIndex
        }

        GeometryReader { outerGeo in
            HStack(spacing: 0) {
                GeometryReader { geo in
                    ZStack(alignment: .topTrailing) {
                        palette.readerBackdrop.color

                        if let nsImage = loadedImage, loadedPageIndex == currentImagePageIndex,
                           nsImage.size.width > 1 && nsImage.size.height > 1 {
                            let displaySize = NativeImageViewportGeometry.displaySize(
                                image: nsImage.size, viewport: geo.size, zoomScale: store.readerZoomScale
                            )
                            let displayW = displaySize.width
                            let displayH = displaySize.height
                            let visiblePan = NativeImageViewportGeometry.clampedPan(
                                CGSize(width: panOffset.width + gesturePan.width, height: panOffset.height + gesturePan.height),
                                displaySize: displaySize, viewport: geo.size
                            )
                            let originX = (geo.size.width - displayW) / 2.0 + visiblePan.width
                            let originY = NativeImageViewportGeometry.originY(
                                displayHeight: displayH, viewportHeight: geo.size.height, clampedPanY: visiblePan.height
                            )
                            let imageFrame = CGRect(x: originX, y: originY, width: displayW, height: displayH)
                            let hasExternalOverlay = (ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay != nil)
                            let renderImage = themedDisplayImage ?? nsImage

                            ZStack(alignment: .topLeading) {
                                Image(nsImage: renderImage)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: displayW, height: displayH)
                                    .background(paperBg.color)
                                    .overlay {
                                        Color.black.opacity(1 - min(1, max(0.25, store.readerBrightness)))
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                    .overlay(Rectangle().strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline))
                                    .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
                                    .position(x: imageFrame.midX, y: imageFrame.midY)

                                if !hasExternalOverlay {
                                    ForEach(store.readerShowsAnnotations ? docExcerpts : []) { ex in
                                        if let norm = ex.rects.first {
                                            let rect = convertNormalizedBottomLeftToView(norm.cgRect, in: imageFrame)
                                            let swatch = MarginTokens.swatch(ex.colorIndex)
                                            let isMasked = store.recallMaskEnabled && !revealedMaskIDs.contains(ex.id)

                                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                .fill(isMasked ? swatch.cardHeader.color.opacity(0.96) : swatch.base.color.opacity(0.26))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                        .stroke(swatch.cardHeader.color, lineWidth: MarginTokens.Stroke.selection)
                                                )
                                                .frame(width: max(16, rect.width), height: max(14, rect.height))
                                                .position(x: rect.midX, y: rect.midY)
                                                .onTapGesture {
                                                    if store.recallMaskEnabled {
                                                        if revealedMaskIDs.contains(ex.id) {
                                                            revealedMaskIDs.remove(ex.id)
                                                        } else {
                                                            revealedMaskIDs.insert(ex.id)
                                                        }
                                                    } else {
                                                        ReaderAnnotationSessionController.shared.pendingSelection = PendingReaderSelection(
                                                            sourceKind: .existingExcerpt,
                                                            documentID: document.id,
                                                            pageIndex: ex.pageIndex,
                                                            selectedText: ex.text,
                                                            ocrText: ex.ocrText,
                                                            croppedImagePath: ex.imagePath,
                                                            pageRects: ex.rects,
                                                            overlayAnchorRect: rect,
                                                            existingExcerptID: ex.id,
                                                            textGeometryAnchor: ex.textGeometryAnchor
                                                        )
                                                        if !store.isDocumentReaderVisible,
                                                           store.studyLinkMode.linksDocumentToMap,
                                                           let nid = ex.linkedNodeID {
                                                            _ = store.focusLinkedMindMapNodeGently(nid)
                                                        }
                                                    }
                                                }
                                        }
                                    }

                                    let activeMarquee: CGRect? = {
                                        if let s = dragStartInImage, let c = dragCurrentInImage {
                                            return CGRect(
                                                x: min(s.x, c.x),
                                                y: min(s.y, c.y),
                                                width: abs(c.x - s.x),
                                                height: abs(c.y - s.y)
                                            )
                                        }
                                        return pendingImageCropSelection
                                    }()

                                    if let marquee = activeMarquee {
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(palette.accent.color.opacity(0.16))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                    .stroke(palette.accent.color, style: StrokeStyle(lineWidth: MarginTokens.Stroke.selection, dash: [5, 3]))
                                            )
                                            .frame(width: marquee.width, height: marquee.height)
                                            .position(x: marquee.midX, y: marquee.midY)
                                    }

                                    // #26282D MN4 Dark Floating Rect Action Capsule when a region is selected
                                    if let sel = pendingImageCropSelection {
                                        imageRectFloatingActionBar(
                                            selection: sel,
                                            imageFrame: imageFrame,
                                            nsImage: nsImage,
                                            viewport: geo.size,
                                            palette: palette
                                        )
                                    }
                                }

                                if hasExternalOverlay {
                                    ImageReaderInteractionBackdrop(
                                        documentID: document.id,
                                        store: store,
                                        panOffset: $panOffset,
                                        gesturePan: $gesturePan,
                                        displaySize: displaySize,
                                        viewportSize: geo.size
                                    )
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }

                                if let makeOverlay = ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay {
                                    makeOverlay(store, document, nil)
                                }

                                if let pulse = activePulse {
                                    let targetRect: CGRect = if let hr = pulse.highlightRect {
                                        convertNormalizedBottomLeftToView(hr.cgRect, in: imageFrame)
                                    } else {
                                        imageFrame.insetBy(dx: displayW * 0.2, dy: displayH * 0.2)
                                    }
                                    PDFPulseHighlighter(
                                        targetRect: targetRect,
                                        colorIndex: store.activeColorIndex,
                                        pageLabel: "原图定位",
                                        triggerID: pulse.id
                                    )
                                }
                            }
                            .contentShape(Rectangle())
                            .onAppear {
                                publishImageViewport(imageFrame)
                            }
                            .onChange(of: document.id) { _, _ in
                                clearPublishedImageViewport()
                                publishImageViewport(imageFrame)
                            }
                            .onChange(of: store.activeDocument?.id) { _, activeID in
                                if activeID == document.id { publishImageViewport(imageFrame) }
                            }
                            .onChange(of: displaySize) { _, newSize in
                                panOffset = NativeImageViewportGeometry.clampedPan(
                                    panOffset, displaySize: newSize, viewport: geo.size
                                )
                                gesturePan = .zero
                            }
                            .onChange(of: geo.size) { _, newSize in
                                panOffset = NativeImageViewportGeometry.clampedPan(
                                    panOffset, displaySize: displaySize, viewport: newSize
                                )
                                gesturePan = .zero
                            }
                            .onChange(of: imageFrame) { _, newFrame in
                                pendingImageCropSelection = nil
                                dragStartInImage = nil
                                dragCurrentInImage = nil
                                publishImageViewport(newFrame)
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let dist = hypot(value.translation.width, value.translation.height)
                                        if store.readerToolMode == .selectText || store.readerToolMode == .hand {
                                            ReaderAnnotationSessionController.shared.clearCrossPaneTextSelections(exceptDocumentID: document.id)
                                            ReaderAnnotationSessionController.shared.pendingSelection = nil
                                        }
                                        if store.readerToolMode == .hand {
                                            gesturePan = value.translation
                                        } else if !hasExternalOverlay && dist >= 3 {
                                            pendingImageCropSelection = nil
                                            if dragStartInImage == nil {
                                                dragStartInImage = value.startLocation
                                            }
                                            dragCurrentInImage = value.location
                                        }
                                    }
                                    .onEnded { value in
                                        let dist = hypot(value.translation.width, value.translation.height)
                                        if dist < 3 && (store.readerToolMode == .selectText || store.readerToolMode == .hand) {
                                            ReaderAnnotationSessionController.shared.clearCrossPaneTextSelections(exceptDocumentID: document.id)
                                            ReaderAnnotationSessionController.shared.pendingSelection = nil
                                            pendingImageCropSelection = nil
                                        }
                                        if store.readerToolMode == .hand {
                                            panOffset = NativeImageViewportGeometry.clampedPan(
                                                CGSize(
                                                    width: panOffset.width + value.translation.width,
                                                    height: panOffset.height + value.translation.height
                                                ),
                                                displaySize: displaySize, viewport: geo.size
                                            )
                                            gesturePan = .zero
                                        } else if !hasExternalOverlay, let s = dragStartInImage, let c = dragCurrentInImage {
                                            let sel = CGRect(
                                                x: min(s.x, c.x),
                                                y: min(s.y, c.y),
                                                width: abs(c.x - s.x),
                                                height: abs(c.y - s.y)
                                            ).intersection(imageFrame)
                                            dragStartInImage = nil
                                            dragCurrentInImage = nil
                                            if sel.width > 10 && sel.height > 10 {
                                                if store.readerToolMode == .ocrBox {
                                                    captureImageExcerptAndOCR(viewSelection: sel, imageFrame: imageFrame, nsImage: nsImage, forceOCR: true)
                                                } else {
                                                    pendingImageCropSelection = sel
                                                }
                                            }
                                        } else {
                                            dragStartInImage = nil
                                            dragCurrentInImage = nil
                                        }
                                    },
                                including: hasExternalOverlay ? .subviews : .all
                            )
                        } else if isImageLoading {
                            ProgressView("正在读取图片…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            Text("无法加载图片：\(document.title)")
                                .font(MarginTokens.Typography.cardBody)
                                .foregroundStyle(palette.secondaryText.color)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }

                        // Margin expansion ("页边留白") is toggled from the excerpt bar / toolbar,
                        // keeping the top-right image canvas unobstructed.
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                if isMarginExtendEnabled {
                    ReaderMarginExtendGutterView(
                        store: store,
                        documentID: document.id,
                        pageIndex: loadedPageIndex,
                        paperColor: paperBg.color,
                        excerpts: docExcerpts,
                        sectionLabel: document.title
                    )
                    .frame(width: min(228, max(168, outerGeo.size.width * 0.28)))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .onReceive(ReaderAnnotationSessionController.shared.$marginExpansionsByDocument) { expansions in
            let expansion = expansions[document.id] ?? .none
            guard isMarginExtendEnabled != expansion.isActive else { return }
            pendingImageCropSelection = nil
            dragStartInImage = nil
            dragCurrentInImage = nil
            if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
            }
            isMarginExtendEnabled = expansion.isActive
        }
        .modifier(NativeReaderSourceRefreshModifier(
            documentID: document.id,
            filePath: document.filePath,
            isFocusedDocument: store.activeDocument?.id == document.id,
            metadataUpdates: store.libraryMetadataUpdates,
            isLoading: $isImageLoading,
            loadedSource: $loadedSource,
            reloadToken: $sourceReloadToken
        ))
        .task(id: "\(document.id)|\(document.filePath)|\(document.fileSize)|page:\(currentImagePageIndex)|reload:\(sourceReloadToken)") {
            imageActionBarSize = .zero
            pendingImageCropSelection = nil
            dragStartInImage = nil
            dragCurrentInImage = nil
            activePulse = nil
            revealedMaskIDs.removeAll()
            panOffset = .zero
            gesturePan = .zero
            await loadAndIndexImage()
            guard !Task.isCancelled else { return }
            if let jump = store.latestPulseJump, jump.documentID == document.id,
               jump.pageIndex == loadedPageIndex, abs(jump.timestamp.timeIntervalSinceNow) < 5 {
                activePulse = jump
            }
        }
        .onDisappear {
            sourceLoadRequestID = UUID()
            imageIndexTask?.cancel()
            imageIndexTask = nil
            imageThemeTask?.cancel()
            imageThemeTask = nil
            imageTitleTask?.cancel()
            imageTitleTask = nil
            imageTitleRequestID = nil
            clearPublishedImageViewport()
        }
        .onChange(of: store.theme) { _, _ in
            refreshThemedDisplayImage()
        }
        .onChange(of: store.darkModePreserveImageColors) { _, _ in
            refreshThemedDisplayImage()
        }
        .onChange(of: store.latestPulseJump) { _, jump in
            guard let jump, jump.documentID == document.id else { return }
            activePulse = jump.pageIndex == loadedPageIndex && !isImageLoading ? jump : nil
        }
    }

    private func publishImageViewport(_ frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        if let previousID = lastPublishedImageDocumentID, previousID != document.id {
            clearPublishedImageViewport()
        }
        lastPublishedImageDocumentID = document.id
        lastPublishedImageFrame = frame
        let session = ReaderAnnotationSessionController.shared
        if session.activeImageViewportFrames[document.id] != frame {
            session.activeImageViewportFrames[document.id] = frame
        }
        if store.activeDocument?.id == document.id, session.activeImageViewportFrame != frame {
            session.activeImageViewportFrame = frame
        }
    }

    private func clearPublishedImageViewport() {
        guard let publishedID = lastPublishedImageDocumentID else { return }
        let session = ReaderAnnotationSessionController.shared
        if session.activeImageViewportFrames[publishedID] == lastPublishedImageFrame {
            session.activeImageViewportFrames.removeValue(forKey: publishedID)
        }
        if store.activeDocument?.id == publishedID,
           session.activeImageViewportFrame == lastPublishedImageFrame {
            session.activeImageViewportFrame = nil
        }
        if session.pendingSelection?.documentID == publishedID {
            session.pendingSelection = nil
        }
        lastPublishedImageDocumentID = nil
        lastPublishedImageFrame = .zero
    }

    @ViewBuilder
    private func imageRectFloatingActionBar(
        selection: CGRect,
        imageFrame: CGRect,
        nsImage: NSImage,
        viewport: CGSize,
        palette: MarginThemePalette
    ) -> some View {
        let qbCornerRadius: CGFloat = MarginTokens.Radius.modal // Exact 12pt QBPopupMenu radius
        let qbTwoTierHeight: CGFloat = 66.5
        let compactSlotWidth: CGFloat = 32
        let narrowSlotWidth: CGFloat = 26
        let hudPointerHeight: CGFloat = 6.5
        let hudShadowPad: CGFloat = NSApplication.shared.activationPolicy() == .prohibited ? 4 : 0
        let hudHostInset: CGFloat = NSApplication.shared.activationPolicy() == .prohibited ? (MarginTokens.Spacing.xxs + 4) : 0
        let compactRowWidth: CGFloat = compactSlotWidth * 9
            + (MarginTokens.Stroke.hairline + 6)
            + MarginTokens.Spacing.sm * 2

        let edge = MarginTokens.Spacing.md
        let outerWidth = min(max(1, viewport.width - edge * 2), compactRowWidth + hudHostInset * 2)
        let barWidth = max(1, min(compactRowWidth, outerWidth - hudHostInset * 2))
        let paletteWidth = MarginTokens.Spacing.xl * 8 + MarginTokens.Spacing.xs * 7 + MarginTokens.Spacing.lg * 2
        let naturalH = imageActionBarSize.height > 0
            ? imageActionBarSize.height
            : (qbTwoTierHeight + hudPointerHeight + hudHostInset * 2)
        let halfW = outerWidth * 0.5
        let halfH = naturalH * 0.5
        let minX = edge + halfW
        let maxX = max(minX, viewport.width - edge - halfW)
        let clampedX = min(max(minX, selection.midX), maxX)
        let minY = halfH + MarginTokens.Spacing.sm
        let maxY = max(minY, viewport.height - halfH - MarginTokens.Spacing.sm)
        let aboveY = selection.minY - halfH - MarginTokens.Spacing.xs
        let belowY = selection.maxY + halfH + MarginTokens.Spacing.xs
        let isAbove: Bool = if aboveY >= minY {
            true
        } else if belowY <= maxY {
            false
        } else {
            selection.midY >= viewport.height * 0.5
        }
        let proposedY = isAbove ? aboveY : belowY
        let clampedY = min(max(minY, proposedY), maxY)
        let maxArrowShift = max(0, halfW - compactSlotWidth)
        let arrowOffsetX = min(maxArrowShift, max(-maxArrowShift, selection.midX - clampedX))

        let hudBg = palette.darkFloatingHUD.color
        let hudDiv = palette.darkFloatingHUDDivider.color
        let hudText = palette.darkFloatingHUDText.color
        let hudMuted = palette.darkFloatingHUDSecondaryText.color

        let capsuleBody = VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                imageExcerptActionItems(
                    slotWidth: compactSlotWidth,
                    selection: selection,
                    imageFrame: imageFrame,
                    nsImage: nsImage,
                    palette: palette
                )
                imageExcerptActionItems(
                    slotWidth: narrowSlotWidth,
                    selection: selection,
                    imageFrame: imageFrame,
                    nsImage: nsImage,
                    palette: palette
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    imageExcerptActionItems(
                        slotWidth: narrowSlotWidth,
                        selection: selection,
                        imageFrame: imageFrame,
                        nsImage: nsImage,
                        palette: palette
                    )
                }
                .frame(width: barWidth, height: qbTwoTierHeight)
            }
            .frame(width: barWidth, height: qbTwoTierHeight)

            if showImageAll16Colors {
                Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(spacing: MarginTokens.Spacing.xs) {
                        ForEach(0..<2, id: \.self) { row in
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                ForEach(0..<8, id: \.self) { col in
                                    let cIdx = row * 8 + col
                                    let sw = MarginTokens.swatch(cIdx)
                                    Button {
                                        store.activeColorIndex = cIdx
                                        captureImageExcerptAndOCR(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, forceOCR: false)
                                        dismissImageCropSelection()
                                    } label: {
                                        MarginMN4SwatchDot(
                                            colorIndex: cIdx,
                                            size: MarginTokens.Spacing.xl,
                                            isSelected: store.activeColorIndex == cIdx,
                                            onDarkSurface: true
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .mn4ReaderPointingHand()
                                    .help(sw.name)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                    .padding(.vertical, MarginTokens.Spacing.sm)
                }
                .frame(
                    width: min(barWidth, paletteWidth),
                    height: MarginTokens.Spacing.xl * 2 + MarginTokens.Spacing.xs + MarginTokens.Spacing.sm * 2
                )
            }

            if showImageCommentComposer {
                Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                HStack(spacing: MarginTokens.Spacing.sm) {
                    MarginMN4Icon(.excerptCommentBubble, size: 14.5, lineWidth: 1.50)
                        .foregroundStyle(hudMuted)
                    TextField(
                        "",
                        text: $imageDraftComment,
                        prompt: Text("输入评论或 $LaTeX$ 批注…").foregroundStyle(hudMuted)
                    )
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(hudText)
                        .onSubmit {
                            commitImageCommentExcerpt(selection: selection, imageFrame: imageFrame, nsImage: nsImage)
                        }
                    Button("添加") {
                        commitImageCommentExcerpt(selection: selection, imageFrame: imageFrame, nsImage: nsImage)
                    }
                        .buttonStyle(.plain)
                        .font(MarginTokens.Typography.toolbarItem(selected: true))
                        .foregroundStyle(palette.accent.color)
                        .disabled(imageDraftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .mn4ReaderPointingHand()
                }
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .frame(height: MarginTokens.docTabBarHeight)
            }
        }
        .frame(width: barWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: qbCornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: qbCornerRadius, style: .continuous)
                    .fill(hudBg.opacity(0.92))
            }
            .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
        }
        .clipShape(RoundedRectangle(cornerRadius: qbCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: qbCornerRadius, style: .continuous)
                .strokeBorder(hudDiv, lineWidth: MarginTokens.Stroke.hairline)
        )

        MN4HeadlessCompactHUDHost(palette: palette) {
            VStack(alignment: .center, spacing: 0) {
                if !isAbove {
                    FloatingHUDPointerTriangle(pointingUp: true)
                        .fill(hudBg)
                        .frame(width: 13, height: hudPointerHeight)
                        .offset(x: arrowOffsetX, y: 0.5)
                        .mn4ReaderArrowCursor()
                        .zIndex(1)
                }

                capsuleBody

                if isAbove {
                    FloatingHUDPointerTriangle(pointingUp: false)
                        .fill(hudBg)
                        .frame(width: 13, height: hudPointerHeight)
                        .offset(x: arrowOffsetX, y: -0.5)
                        .mn4ReaderArrowCursor()
                        .zIndex(1)
                }
            }
            .padding(hudShadowPad)
            .preferredColorScheme(.dark)
            .mn4ReaderArrowCursor()
        }
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear { imageActionBarSize = geometry.size }
                    .onChange(of: geometry.size) { _, size in imageActionBarSize = size }
            }
        )
        .frame(maxWidth: outerWidth)
        .position(x: clampedX, y: clampedY)
    }

    private func imageExcerptActionItems(
        slotWidth: CGFloat,
        selection: CGRect,
        imageFrame: CGRect,
        nsImage: NSImage,
        palette: MarginThemePalette
    ) -> some View {
        let quickSwatches: [Int] = [0, 1, 2, 3, 15, 8, 4, 6]
        let hudText = palette.darkFloatingHUDText.color
        let hudHoverBg = palette.darkFloatingHUDHover.color
        let hudDiv = palette.darkFloatingHUDDivider.color
        let focusedNode = store.focusedNodeID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
            ?? store.nodes.max(by: { $0.updatedAt < $1.updatedAt })
            ?? store.nodes.last

        return VStack(spacing: 0) {
            // Tier 1: 8 MN4 QBPopupMenu Quick Swatches + 16-Color Grid Toggle (32pt)
            HStack(spacing: 0) {
                ForEach(quickSwatches, id: \.self) { idx in
                    let swatch = MarginTokens.swatch(idx)
                    Button {
                        store.activeColorIndex = idx
                        captureImageExcerptAndOCR(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, forceOCR: false)
                        dismissImageCropSelection()
                    } label: {
                        MarginMN4SwatchDot(
                            colorIndex: idx,
                            size: 16,
                            isSelected: store.activeColorIndex == idx,
                            onDarkSurface: true
                        )
                        .frame(width: slotWidth, height: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand()
                    .help("以\(swatch.name)摘录图片")
                }

                Button {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        showImageAll16Colors.toggle()
                        if showImageAll16Colors { showImageCommentComposer = false }
                    }
                } label: {
                    imageHUDIconSlot(
                        MarginMN4Icon(showImageAll16Colors ? .chevronUp : .gridView, size: 16.5, lineWidth: 1.50),
                        slotWidth: slotWidth,
                        tint: showImageAll16Colors ? palette.accent.color : palette.darkFloatingHUDSecondaryText.color,
                        isActive: showImageAll16Colors,
                        hoverBg: hudHoverBg,
                        key: "色板"
                    )
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
                .accessibilityLabel("摘录色板")
                .help(showImageAll16Colors ? "收起摘录色板" : "展开全部 16 色摘录色板")
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 32)

            Rectangle()
                .fill(hudDiv)
                .frame(height: MarginTokens.Stroke.hairline)

            // Tier 2: Crisp QBPopupMenu Action Row (34pt)
            HStack(spacing: 0) {
            // 1. 摘录 / 加入脑图
            imageHUDVectorButton(
                "摘录",
                glyph: .rectExcerpt,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: store.isDocumentReaderVisible ? "保存文档图片摘录 (⌘E)" : "框选摘录并加入脑图卡片 (⌘E)"
            ) {
                captureImageExcerptAndOCR(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, forceOCR: false)
                dismissImageCropSelection()
            }

            if !store.isDocumentReaderVisible {
            // 2. 合并到学习集卡片
            imageHUDVectorButton(
                "合并",
                glyph: .mergeIntoCard,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: focusedNode.map { "合并到卡片：\($0.title)" } ?? "合并入脑图卡片（尚无卡片时自动新建）"
            ) {
                mergeImageSelectionIntoNode(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, fallbackNode: focusedNode)
                dismissImageCropSelection()
            }
            }

            // 3. 评论
            imageHUDVectorButton(
                "评论",
                glyph: .commentBubble,
                slotWidth: slotWidth,
                tint: hudText,
                isActive: showImageCommentComposer,
                hoverBg: hudHoverBg,
                help: "添加批注评论并摘录"
            ) {
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                    showImageCommentComposer.toggle()
                    if showImageCommentComposer { showImageAll16Colors = false }
                }
            }

            if !store.isDocumentReaderVisible {
            // 4. 设为标题
            imageHUDVectorButton(
                "设标题",
                glyph: .setAsTitle,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "识别选区文字并设为卡片标题"
            ) {
                applyImageSelectionAsTitle(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, fallbackNode: focusedNode)
                dismissImageCropSelection()
            }

            // 5. 填空 Cloze
            Button {
                captureImageExcerptAndOCR(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, forceOCR: true, asCloze: true)
                dismissImageCropSelection()
            } label: {
                imageHUDIconSlot(
                    MarginMN4Icon(.excerptClozeBracket, size: 16.5, lineWidth: 1.50),
                    slotWidth: slotWidth,
                    tint: hudText,
                    hoverBg: hudHoverBg,
                    key: "填空"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("填空")
            .help("离线识别并生成填空闪卡 (Cloze)")
            }

            // 6. 离线 OCR
            imageHUDVectorButton(
                "离线OCR",
                glyph: .visionOCR,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "离线 Apple Vision OCR 提取文字 (⇧⌘O)"
            ) {
                captureImageExcerptAndOCR(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, forceOCR: true)
                dismissImageCropSelection()
            }

            // 7. 复制
            imageHUDVectorButton(
                "复制",
                glyph: .copyClip,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "复制选区截图 (⌘C)"
            ) {
                copyImageSelectionToPasteboard(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage)
                dismissImageCropSelection()
            }

            imageHUDSeparator(hudDiv)

            // 8. 删除 / 清除选区（静息态纯白，仅 Hover 态显示危险红）
            Button {
                dismissImageCropSelection()
            } label: {
                let isDangerHover = !store.isDocumentReaderVisible && hoveredImageActionKey == "删除"
                MarginMN4Icon(store.isDocumentReaderVisible ? .closeCross : .libraryTrash, size: 16.5, lineWidth: 1.50)
                    .foregroundStyle(isDangerHover ? palette.statusDanger.color : hudText)
                    .frame(width: slotWidth, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(isDangerHover ? palette.statusDanger.opacity(0.20) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                hoveredImageActionKey = inside ? "删除" : (hoveredImageActionKey == "删除" ? nil : hoveredImageActionKey)
            }
            .accessibilityLabel("清除图片框选")
            .help("清除选区 (Esc)")
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 34)
        }
        .frame(height: 66.5)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func imageHUDSeparator(_ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: MarginTokens.Stroke.hairline, height: 18)
            .padding(.horizontal, 3)
    }

    private func imageHUDIconSlot<IconContent: View>(
        _ icon: IconContent,
        slotWidth: CGFloat,
        tint: Color,
        isActive: Bool = false,
        hoverBg: Color,
        key: String
    ) -> some View {
        icon
            .foregroundStyle(tint)
            .frame(width: slotWidth, height: 28)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .fill((isActive || hoveredImageActionKey == key) ? hoverBg : Color.clear)
            )
            .contentShape(Rectangle())
            .mn4ReaderPointingHand()
            .onHover { inside in
                hoveredImageActionKey = inside ? key : (hoveredImageActionKey == key ? nil : hoveredImageActionKey)
            }
    }

    private func imageHUDVectorButton(
        _ title: String,
        glyph: MN4ReaderVectorGlyphKind,
        slotWidth: CGFloat,
        tint: Color,
        isActive: Bool = false,
        hoverBg: Color,
        help: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            imageHUDIconSlot(
                MN4ReaderVectorIcon(glyph, size: 16.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: tint,
                isActive: isActive,
                hoverBg: hoverBg,
                key: title
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(help ?? title)
    }

    private func dismissImageCropSelection() {
        pendingImageCropSelection = nil
        showImageAll16Colors = false
        showImageCommentComposer = false
        imageDraftComment = ""
    }

    private func persistImageExcerpt(_ image: CGImage) -> String? {
        let representation = NSBitmapImageRep(cgImage: image)
        guard let png = representation.representation(using: .png, properties: [:]) else {
            store.showToast("无法保存图片摘录，请重试")
            return nil
        }
        let destination = store.database.mediaDirectoryURL.appendingPathComponent("img_excerpt_\(UUID().uuidString).png")
        do {
            try png.write(to: destination, options: .atomic)
            return destination.path
        } catch {
            store.showToast("保存图片摘录失败：\(error.localizedDescription)")
            return nil
        }
    }

    private func cropImageRegion(
        viewSelection: CGRect,
        imageFrame: CGRect,
        nsImage: NSImage,
        persistToMedia: Bool
    ) -> (codableNorm: CodableRect, croppedCG: CGImage, savedPath: String?)? {
        let normX = max(0, min(1, (viewSelection.minX - imageFrame.minX) / max(1, imageFrame.width)))
        let normW = max(0.01, min(1 - normX, viewSelection.width / max(1, imageFrame.width)))
        let normTop = max(0, min(1, (viewSelection.minY - imageFrame.minY) / max(1, imageFrame.height)))
        let normH = max(0.01, min(1 - normTop, viewSelection.height / max(1, imageFrame.height)))
        let normBottomY = max(0, 1.0 - normTop - normH)

        let codableNorm = CodableRect(
            x: Double(normX),
            y: Double(normBottomY),
            width: Double(normW),
            height: Double(normH),
            isNormalized: true
        )

        guard let cgFull = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let cropPx = CGRect(
            x: CGFloat(cgFull.width) * normX,
            y: CGFloat(cgFull.height) * normTop,
            width: max(8, CGFloat(cgFull.width) * normW),
            height: max(8, CGFloat(cgFull.height) * normH)
        )
        guard let croppedCG = cgFull.cropping(to: cropPx) else { return nil }

        var savedCropPath: String? = nil
        if persistToMedia {
            guard let path = persistImageExcerpt(croppedCG) else { return nil }
            savedCropPath = path
        }
        return (codableNorm, croppedCG, savedCropPath)
    }

    private func mergeImageSelectionIntoNode(
        viewSelection: CGRect,
        imageFrame: CGRect,
        nsImage: NSImage,
        fallbackNode: MindMapNode?
    ) {
        guard case .studySet = store.activeRoute else { return }
        guard let crop = cropImageRegion(viewSelection: viewSelection, imageFrame: imageFrame, nsImage: nsImage, persistToMedia: true) else { return }
        if store.focusedNodeID == nil, let fallbackNode {
            store.focusedNodeID = fallbackNode.id
        }
        let sel = PendingReaderSelection(
            sourceKind: .rectSelection,
            documentID: document.id,
            pageIndex: loadedPageIndex,
            selectedText: "图片框选摘录 · \(document.title)",
            croppedImagePath: crop.savedPath,
            pageRects: [crop.codableNorm],
            overlayAnchorRect: viewSelection
        )
        ReaderAnnotationSessionController.shared.mergeSelectionIntoFocusedNode(
            selection: sel,
            colorIndex: store.activeColorIndex,
            store: store
        )
    }

    private func commitImageCommentExcerpt(
        selection: CGRect,
        imageFrame: CGRect,
        nsImage: NSImage
    ) {
        let trimmed = imageDraftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let owner = store.readerAnnotationStudySetID,
              let crop = cropImageRegion(viewSelection: selection, imageFrame: imageFrame, nsImage: nsImage, persistToMedia: false) else { return }
        let existing = store.excerpts.first {
            $0.studySetID == owner && $0.documentID == document.id && $0.pageIndex == loadedPageIndex
                && $0.kind == .rectImage && $0.rects == [crop.codableNorm]
        }
        let excerpt: Excerpt
        if let existing {
            excerpt = existing
        } else {
            guard let imagePath = persistImageExcerpt(crop.croppedCG) else { return }
            let (created, _) = store.createExcerpt(
                documentID: document.id,
                pageIndex: loadedPageIndex,
                kind: .rectImage,
                text: "图片框选摘录 · \(document.title)",
                imagePath: imagePath,
                rects: [crop.codableNorm],
                colorIndex: store.activeColorIndex,
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            )
            excerpt = created
        }
        guard ReaderExcerptCommentPersistence.append(trimmed, to: excerpt, store: store) else { return }
        store.showToast("已保存图片批注")
        dismissImageCropSelection()
    }

    private func applyImageSelectionAsTitle(
        viewSelection: CGRect,
        imageFrame: CGRect,
        nsImage: NSImage,
        fallbackNode: MindMapNode?
    ) {
        guard case .studySet(let studySetID) = store.activeRoute,
              let crop = cropImageRegion(
                viewSelection: viewSelection, imageFrame: imageFrame,
                nsImage: nsImage, persistToMedia: false
              ) else { return }
        imageTitleTask?.cancel()
        let requestID = UUID()
        imageTitleRequestID = requestID
        let immutableCrop = NativeImmutableReaderImage(image: crop.croppedCG)
        let sourceRoute = store.activeRoute
        let sourceDocumentID = document.id
        let sourcePath = document.filePath
        let sourceVersion = loadedSourceVersion
        let sourcePageIndex = loadedPageIndex
        let fallbackTitle = document.title
        let targetNodeID = fallbackNode?.id
        let colorIndex = store.activeColorIndex
        let selectionRect = crop.codableNorm
        let storeRef = store
        let recognizer = Task.detached(priority: .userInitiated) { () -> String? in
            guard !Task.isCancelled else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            let handler = VNImageRequestHandler(cgImage: immutableCrop.image, options: [:])
            try? handler.perform([request])
            guard !Task.isCancelled else { return nil }
            return (request.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        imageTitleTask = Task { @MainActor in
            defer {
                if imageTitleRequestID == requestID {
                    imageTitleTask = nil
                    imageTitleRequestID = nil
                }
            }
            let recognized = await withTaskCancellationHandler {
                await recognizer.value
            } onCancel: {
                recognizer.cancel()
            }
            guard !Task.isCancelled, imageTitleRequestID == requestID,
                  storeRef.activeRoute == sourceRoute,
                  let currentDocument = storeRef.database.getDocument(id: sourceDocumentID),
                  !currentDocument.isTrashed, currentDocument.filePath == sourcePath,
                  NativeReaderSourceVersion(url: URL(fileURLWithPath: sourcePath)) == sourceVersion,
                  let recognized else { return }
            let resolvedTitle = String((recognized.isEmpty ? fallbackTitle : recognized).prefix(80))

            if let targetNodeID {
                // Resolve the live node after OCR; preserve edits made while recognition ran.
                guard var node = storeRef.nodes.first(where: {
                    $0.id == targetNodeID && $0.studySetID == studySetID
                }) else { return }
                MarginUndoManager.shared.recordSnapshot(in: storeRef, actionName: "设为卡片标题")
                node.title = resolvedTitle
                storeRef.updateNode(node)
                storeRef.showToast("已设为卡片标题")
            } else {
                guard let imagePath = persistImageExcerpt(immutableCrop.image) else { return }
                let (_, created) = storeRef.createExcerpt(
                    documentID: sourceDocumentID,
                    pageIndex: sourcePageIndex,
                    kind: recognized.isEmpty ? .rectImage : .ocrText,
                    text: resolvedTitle,
                    ocrText: recognized.isEmpty ? nil : recognized,
                    imagePath: imagePath,
                    rects: [selectionRect],
                    colorIndex: colorIndex,
                    autoAddNode: true
                )
                guard var node = created else { return }
                node.title = resolvedTitle
                node.bodyText = ""
                storeRef.updateNode(node)
                storeRef.showToast("已创建纯标题卡片")
            }
        }
    }

    private func copyImageSelectionToPasteboard(
        viewSelection: CGRect,
        imageFrame: CGRect,
        nsImage: NSImage
    ) {
        guard let crop = cropImageRegion(viewSelection: viewSelection, imageFrame: imageFrame, nsImage: nsImage, persistToMedia: false) else { return }
        let croppedImg = NSImage(cgImage: crop.croppedCG, size: NSSize(width: crop.croppedCG.width, height: crop.croppedCG.height))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([croppedImg])
        store.showToast("已复制截图")
    }

    @MainActor
    private func loadAndIndexImage() async {
        let loadID = UUID()
        sourceLoadRequestID = loadID
        imageIndexTask?.cancel()
        imageIndexTask = nil
        imageThemeTask?.cancel()
        imageThemeTask = nil
        clearPublishedImageViewport()
        isImageLoading = true
        loadedSource = nil
        loadedSourceVersion = nil
        loadedImage = nil
        themedDisplayImage = nil
        themedImageSignature = ""
        let url = URL(fileURLWithPath: document.filePath)
        let sourcePath = document.filePath
        let docID = document.id
        let requestedPage = currentImagePageIndex
        let db = store.database
        let loader = Task.detached(priority: .userInitiated) { () -> NativeDecodedReaderImage? in
            guard !Task.isCancelled else { return nil }
            let revision = ReaderDocumentSourceRevision.read(filePath: sourcePath)
            let version = NativeReaderSourceVersion(revision: revision)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let pageCount = CGImageSourceGetCount(source)
            guard pageCount > 0 else { return nil }
            let pageIndex = min(requestedPage, pageCount - 1)
            let properties = CGImageSourceCopyPropertiesAtIndex(source, pageIndex, nil) as? [CFString: Any]
            let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 1
            let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 1
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, max(width, height)),
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, pageIndex, options as CFDictionary),
                  !Task.isCancelled,
                  ReaderDocumentSourceRevision.read(filePath: sourcePath) == revision else { return nil }
            return NativeDecodedReaderImage(
                image: image, pageIndex: pageIndex, pageCount: pageCount, version: version,
                source: NativeReaderLoadedSource(
                    documentID: docID, filePath: sourcePath, revision: revision, attachments: [:]
                )
            )
        }
        let decoded = await withTaskCancellationHandler {
            await loader.value
        } onCancel: {
            loader.cancel()
        }
        guard !Task.isCancelled, sourceLoadRequestID == loadID else { return }
        guard let decoded,
              let currentDocument = db.getDocument(id: docID), !currentDocument.isTrashed,
              currentDocument.filePath == sourcePath,
              ReaderDocumentSourceRevision.read(filePath: sourcePath) == decoded.source.revision else {
            isImageLoading = false
            return
        }
        loadedPageIndex = decoded.pageIndex
        loadedSourceVersion = decoded.version
        let metadataChanged = (try? db.inTransaction { () throws -> Bool in
            guard var current = db.getDocument(id: docID), !current.isTrashed,
                  current.filePath == sourcePath,
                  NativeReaderSourceVersion(url: url) == decoded.version else { return false }
            let page = max(0, min(current.currentPage, decoded.pageCount - 1))
            guard current.pageCount != decoded.pageCount || current.currentPage != page else { return false }
            current.pageCount = decoded.pageCount
            current.currentPage = page
            current.readingProgress = Double(page + 1) / Double(decoded.pageCount)
            try db.upsertDocument(current)
            return true
        }) ?? false
        if metadataChanged { store.reloadAll() }
        loadedImage = NSImage(
            cgImage: decoded.image,
            size: NSSize(width: decoded.image.width, height: decoded.image.height)
        )
        loadedSource = decoded.source
        isImageLoading = false
        refreshThemedDisplayImage()

        // Cache OCR against the source bytes, not the existence of a title row.
        // A replaced image invalidates generated page text while preserving excerpts.
        let signature = "\(sourcePath)|\(decoded.version?.cacheIdentity ?? "missing")|\(decoded.pageCount)"
        let sourceKey = "reader.image.source.\(docID)"
        let pageKey = "reader.image.ocr.\(docID).\(decoded.pageIndex)"
        imageIndexTask = Task.detached(priority: .utility) {
            do {
                let shouldIndex = try db.inTransaction { () throws -> Bool in
                    try Task.checkCancellation()
                    guard let current = db.getDocument(id: docID), !current.isTrashed,
                          current.filePath == sourcePath,
                          NativeReaderSourceVersion(url: url) == decoded.version else { return false }
                    let previousSignature = db.getSetting(forKey: sourceKey)
                    if let previousSignature, previousSignature != signature {
                        try db.replaceDocumentPageTexts(documentID: docID, pageTexts: [])
                    }
                    if previousSignature != signature {
                        db.setSetting(signature, forKey: sourceKey)
                    }
                    try Task.checkCancellation()
                    let existing = db.getDocumentPageText(documentID: docID, pageIndex: decoded.pageIndex)
                    if previousSignature == nil || previousSignature == signature,
                       let existing, !existing.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // Reuse an accurate CLI/manual OCR pass for these same source bytes.
                        db.setSetting(signature, forKey: pageKey)
                        return false
                    }
                    return db.getSetting(forKey: pageKey) != signature || existing == nil
                }
                guard shouldIndex else { return }
                try Task.checkCancellation()
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .fast
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                let handler = VNImageRequestHandler(cgImage: decoded.image, options: [:])
                try handler.perform([request])
                try Task.checkCancellation()
                let text = (request.results ?? [])
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n")
                try db.inTransaction {
                    try Task.checkCancellation()
                    guard let current = db.getDocument(id: docID), !current.isTrashed,
                          current.filePath == sourcePath,
                          NativeReaderSourceVersion(url: url) == decoded.version,
                          db.getSetting(forKey: sourceKey) == signature else { return }
                    // A manual/accurate pass may finish after this automatic pass
                    // started. Its result takes precedence over background fast OCR.
                    let latestPage = db.getDocumentPageText(documentID: docID, pageIndex: decoded.pageIndex)
                    if let latestPage,
                       !latestPage.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || db.getSetting(forKey: pageKey) == signature {
                        db.setSetting(signature, forKey: pageKey)
                        try Task.checkCancellation()
                        return
                    }
                    try db.upsertDocumentPageText(
                        documentID: docID,
                        documentTitle: current.title,
                        pageIndex: decoded.pageIndex,
                        rawText: current.title,
                        ocrText: text
                    )
                    db.setSetting(signature, forKey: pageKey)
                    try Task.checkCancellation()
                }
            } catch {
                // A cancelled or failed OCR pass leaves the document available to read.
            }
        }
    }

    private func refreshThemedDisplayImage() {
        guard let source = loadedImage else {
            imageThemeTask?.cancel()
            imageThemeTask = nil
            themedDisplayImage = nil
            themedImageSignature = ""
            return
        }
        let theme = store.theme
        let preserveColors = store.darkModePreserveImageColors
        let isDark = store.palette.isDark
        let pageIndex = loadedPageIndex
        let signature = "\(document.id)|\(pageIndex)|\(theme.rawValue)|\(preserveColors)"
        guard themedImageSignature != signature else { return }
        imageThemeTask?.cancel()
        imageThemeTask = nil
        themedImageSignature = signature
        guard theme != .lightWhite,
              let sourceCG = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            themedDisplayImage = source
            return
        }

        let immutableSource = NativeImmutableReaderImage(image: sourceCG)
        let imageSize = source.size
        let renderer = Task.detached(priority: .userInitiated) { () -> NativeImmutableReaderImage? in
            guard !Task.isCancelled else { return nil }
            let shouldFilter = (isDark && !preserveColors)
                || PDFThemeFilterPipeline.hasLightPaperBackground(immutableSource.image)
            let rendered = shouldFilter
                ? PDFThemeFilterPipeline.filteredCGImage(
                    immutableSource.image, for: theme, preserveImageColors: preserveColors
                )
                : immutableSource.image
            guard !Task.isCancelled else { return nil }
            return NativeImmutableReaderImage(image: rendered)
        }
        imageThemeTask = Task { @MainActor in
            let rendered = await withTaskCancellationHandler {
                await renderer.value
            } onCancel: {
                renderer.cancel()
            }
            guard !Task.isCancelled, themedImageSignature == signature,
                  loadedPageIndex == pageIndex, loadedImage != nil, let rendered else { return }
            themedDisplayImage = NSImage(cgImage: rendered.image, size: imageSize)
            imageThemeTask = nil
        }
    }

    private func convertNormalizedBottomLeftToView(_ norm: CGRect, in imageFrame: CGRect) -> CGRect {
        let x = imageFrame.minX + norm.minX * imageFrame.width
        let y = imageFrame.minY + (1.0 - norm.maxY) * imageFrame.height
        return CGRect(x: x, y: y, width: norm.width * imageFrame.width, height: norm.height * imageFrame.height)
    }

    private func captureImageExcerptAndOCR(viewSelection: CGRect, imageFrame: CGRect, nsImage: NSImage, forceOCR: Bool, asCloze: Bool = false) {
        guard store.readerAnnotationStudySetID != nil,
              let crop = cropImageRegion(viewSelection: viewSelection, imageFrame: imageFrame, nsImage: nsImage, persistToMedia: true) else { return }
        let codableNorm = crop.codableNorm
        let croppedCG = crop.croppedCG
        let savedCropPath = crop.savedPath
        let sourceRoute = store.activeRoute
        let isDocumentReader = store.isDocumentReaderVisible
        let shouldRunOCR = forceOCR || store.readerToolMode == .ocrBox || (!isDocumentReader && store.activeStudySet?.autoOCR == true)
        let wantsCloze = asCloze && !isDocumentReader
        let docID = document.id
        let sourcePageIndex = loadedPageIndex
        let sourcePath = document.filePath
        let sourceVersion = loadedSourceVersion
        let colorIndex = store.activeColorIndex
        let cropPath = savedCropPath
        let storeRef = store

        if shouldRunOCR {
            Task.detached(priority: .userInitiated) {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                let handler = VNImageRequestHandler(cgImage: croppedCG, options: [:])
                try? handler.perform([req])
                let recognized = (req.results ?? [])
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n")

                await MainActor.run {
                    guard storeRef.activeRoute == sourceRoute,
                          storeRef.mountedDocuments.contains(where: { $0.id == docID }),
                          let current = storeRef.database.getDocument(id: docID), !current.isTrashed,
                          current.filePath == sourcePath,
                          NativeReaderSourceVersion(url: URL(fileURLWithPath: sourcePath)) == sourceVersion else { return }
                    let finalText = recognized.isEmpty ? "图片框选摘录" : recognized
                    let cleanCloze = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let clozeSpans: [ClozeSpan] = (wantsCloze && !cleanCloze.isEmpty)
                        ? [ClozeSpan(clozeIndex: 1, location: 0, length: (cleanCloze as NSString).length, answerText: cleanCloze)]
                        : []
                    let (excerpt, _) = storeRef.createExcerpt(
                        documentID: docID,
                        pageIndex: sourcePageIndex,
                        kind: recognized.isEmpty ? .rectImage : .ocrText,
                        text: finalText,
                        ocrText: recognized.isEmpty ? nil : recognized,
                        imagePath: cropPath,
                        rects: [codableNorm],
                        colorIndex: colorIndex,
                        clozeSpans: clozeSpans,
                        autoAddNode: isDocumentReader ? false : nil
                    )
                    guard storeRef.database.getExcerpt(id: excerpt.id) != nil else { return }
                    storeRef.showToast(wantsCloze ? "已保存图片填空摘录" : (recognized.isEmpty ? "已保存图片摘录" : "已保存识别文字摘录"))
                }
            }
        } else {
            let (excerpt, _) = store.createExcerpt(
                documentID: docID,
                pageIndex: sourcePageIndex,
                kind: .rectImage,
                text: "图片框选摘录 · \(document.title)",
                imagePath: savedCropPath,
                rects: [codableNorm],
                colorIndex: colorIndex,
                autoAddNode: isDocumentReader ? false : nil
            )
            guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
            store.showToast(isDocumentReader ? "已保存文档图片摘录" : "已保存图片摘录")
        }
    }
}

// MARK: - Native AppKit Click & Hand-Pan Backdrop for Image Reader (`ImageReaderInteractionBackdrop`)

private struct ImageReaderInteractionBackdrop: NSViewRepresentable {
    let documentID: String
    @ObservedObject var store: MarginWorkspaceStore
    @Binding var panOffset: CGSize
    @Binding var gesturePan: CGSize
    let displaySize: CGSize
    let viewportSize: CGSize

    func makeNSView(context: Context) -> ImageReaderInteractionNSView {
        let view = ImageReaderInteractionNSView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: ImageReaderInteractionNSView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: ImageReaderInteractionNSView) {
        if view.documentID != documentID || store.readerToolMode != .hand {
            view.cancelPan()
        }
        view.documentID = documentID
        view.store = store
        view.displaySize = displaySize
        view.viewportSize = viewportSize
        view.panOffset = NativeImageViewportGeometry.clampedPan(
            panOffset, displaySize: displaySize, viewport: viewportSize
        )
        view.onPanOffsetChanged = { offset in
            panOffset = offset
            gesturePan = .zero
        }
        view.window?.invalidateCursorRects(for: view)
    }

    static func dismantleNSView(_ nsView: ImageReaderInteractionNSView, coordinator: ()) {
        nsView.cancelPan()
        nsView.onPanOffsetChanged = nil
        nsView.store = nil
    }
}

@MainActor
private final class ImageReaderInteractionNSView: NSView {
    var documentID: String = ""
    weak var store: MarginWorkspaceStore?
    var displaySize: CGSize = .zero
    var viewportSize: CGSize = .zero
    var panOffset: CGSize = .zero
    var onPanOffsetChanged: ((CGSize) -> Void)?
    private var dragStartPoint: CGPoint?
    private var dragStartOffset: CGSize = .zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if store?.readerToolMode == .hand {
            addCursorRect(bounds, cursor: dragStartPoint == nil ? .openHand : .closedHand)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelPan() }
    }

    func cancelPan() {
        guard dragStartPoint != nil else { return }
        dragStartPoint = nil
        dragStartOffset = .zero
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: self)
    }

    private func setPan(_ offset: CGSize) {
        let bounded = NativeImageViewportGeometry.clampedPan(
            offset, displaySize: displaySize, viewport: viewportSize
        )
        guard bounded != panOffset else { return }
        panOffset = bounded
        onPanOffsetChanged?(bounded)
    }

    override func mouseDown(with event: NSEvent) {
        let session = ReaderAnnotationSessionController.shared
        session.clearCrossPaneTextSelections(exceptDocumentID: documentID)
        session.pendingSelection = nil
        window?.makeFirstResponder(self)
        if store?.readerToolMode == .hand {
            dragStartPoint = convert(event.locationInWindow, from: nil)
            dragStartOffset = panOffset
            NSCursor.closedHand.set()
        } else {
            cancelPan()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard store != nil else {
            super.scrollWheel(with: event)
            return
        }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let delta = CGSize(width: event.scrollingDeltaX * scale, height: event.scrollingDeltaY * scale)
        guard delta.width.isFinite, delta.height.isFinite,
              delta.width != 0 || delta.height != 0 else { return }
        setPan(CGSize(width: panOffset.width + delta.width, height: panOffset.height + delta.height))
    }

    private func zoom(to requestedScale: Double, around point: CGPoint) {
        guard let store else { return }
        let previousScale = ReaderZoomLimits.clamp(store.readerZoomScale)
        let nextScale = ReaderZoomLimits.clamp(requestedScale)
        guard abs(nextScale - previousScale) > 0.0001 else { return }
        let ratio = CGFloat(nextScale / previousScale)
        let relativePoint = CGPoint(
            x: point.x - viewportSize.width * 0.5,
            y: point.y - viewportSize.height * 0.5
        )
        let anchoredOffset = CGSize(
            width: relativePoint.x - (relativePoint.x - panOffset.width) * ratio,
            height: relativePoint.y - (relativePoint.y - panOffset.height) * ratio
        )
        displaySize = CGSize(width: displaySize.width * ratio, height: displaySize.height * ratio)
        setPan(anchoredOffset)
        store.readerZoomScale = nextScale
    }

    override func magnify(with event: NSEvent) {
        guard let store else {
            super.magnify(with: event)
            return
        }
        let factor = 1 + Double(event.magnification)
        guard factor.isFinite, factor > 0 else { return }
        zoom(to: store.readerZoomScale * factor, around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        guard let store else {
            super.smartMagnify(with: event)
            return
        }
        zoom(
            to: store.readerZoomScale > 1.01 ? 1 : 2,
            around: convert(event.locationInWindow, from: nil)
        )
    }

    override func mouseDragged(with event: NSEvent) {
        guard store?.readerToolMode == .hand, let start = dragStartPoint else {
            cancelPan()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        setPan(CGSize(
            width: dragStartOffset.width + point.x - start.x,
            height: dragStartOffset.height + point.y - start.y
        ))
    }

    override func mouseUp(with event: NSEvent) {
        if store?.readerToolMode == .hand, dragStartPoint != nil {
            mouseDragged(with: event)
        }
        cancelPan()
        if store?.readerToolMode == .hand { NSCursor.openHand.set() }
    }
}
