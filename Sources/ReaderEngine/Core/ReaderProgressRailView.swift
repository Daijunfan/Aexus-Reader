import SwiftUI
import AppKit
import MarginCore

/// The reference progress control floats above paper: one hairline track, circular
/// history buttons and a centered translucent page badge, with no permanent footer.
@MainActor
struct ReaderProgressRailView<PageJumpContent: View>: View {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: ReaderCoreController
    let document: MarginDocument
    @ObservedObject private var epubNavigation = EPUBReaderNavigationCenter.shared
    @State private var scrubbedFraction: Double?
    @State private var hoveredFraction: Double?
    @State private var scrubDocumentID: String?
    @State private var isPagePillHovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let pageJumpContent: () -> PageJumpContent

    init(store: MarginWorkspaceStore, controller: ReaderCoreController, document: MarginDocument,
         @ViewBuilder pageJumpContent: @escaping () -> PageJumpContent) {
        self.store = store
        self.controller = controller
        self.document = document
        self.pageJumpContent = pageJumpContent
    }

    private var palette: MarginThemePalette { store.palette }
    private var pageCount: Int { max(1, document.pageCount) }
    private var currentPage: Int { min(pageCount - 1, max(0, store.activePageIndex)) }
    private var epubLocation: EPUBReadingLocation? {
        document.format == .epub ? epubNavigation.location(for: document.id) : nil
    }
    private var currentFraction: Double {
        epubLocation?.bookProgress ?? ReaderPageNavigationModel.fraction(pageIndex: currentPage, pageCount: pageCount)
    }
    private var previewFraction: Double? { scrubbedFraction ?? hoveredFraction }
    private var displayedFraction: Double { previewFraction ?? currentFraction }
    private var previewDestination: (sectionIndex: Int, fraction: Double) {
        if document.format == .epub,
           let destination = epubNavigation.destination(documentID: document.id, bookProgress: displayedFraction) {
            return destination
        }
        return (ReaderPageNavigationModel.pageIndex(fraction: displayedFraction, pageCount: pageCount), 0)
    }
    private var previewPage: Int { previewDestination.sectionIndex }
    private var chapterTitle: String? {
        if document.format == .epub {
            return epubNavigation.sections[document.id]?.first(where: { $0.sectionIndex == previewPage })?.title
                ?? (epubLocation?.sectionIndex == previewPage ? epubLocation?.sectionTitle : nil)
        }
        return ReaderPageNavigationModel.chapterTitle(pageIndex: previewPage, toc: controller.currentTOC)
    }
    static func formattedPageRange(
        pageIndex: Int,
        pageCount: Int,
        isTwoPage: Bool,
        displaysAsBook: Bool = false
    ) -> String {
        let total = max(1, pageCount)
        let clamped = min(total - 1, max(0, pageIndex))
        guard isTwoPage, total > 1 else {
            return "\(clamped + 1) / \(total)"
        }
        let spreadStart: Int
        let spreadEnd: Int
        if displaysAsBook {
            if clamped == 0 {
                spreadStart = 0
                spreadEnd = 0
            } else {
                spreadStart = ((clamped - 1) / 2) * 2 + 1
                spreadEnd = min(total - 1, spreadStart + 1)
            }
        } else {
            spreadStart = (clamped / 2) * 2
            spreadEnd = min(total - 1, spreadStart + 1)
        }
        if spreadEnd > spreadStart {
            return "\(spreadStart + 1)-\(spreadEnd + 1) / \(total)"
        }
        return "\(spreadStart + 1) / \(total)"
    }

    private var isPDFTwoPageSpread: Bool {
        store.readerDisplayMode == .twoPage
            || (store.readerDisplayMode == .continuous && store.readerTwoPageContinuous)
    }

    private var badgeTitle: String {
        if document.format == .epub {
            if previewFraction != nil { return "\(previewPage + 1) / \(pageCount) · \(Int((displayedFraction * 100).rounded()))%" }
            if let location = epubLocation {
                if store.readerDisplayMode == .twoPage && location.viewportPageCount > 1 {
                    let spreadRange = Self.formattedPageRange(
                        pageIndex: location.viewportPageIndex,
                        pageCount: location.viewportPageCount,
                        isTwoPage: true
                    )
                    return "\(spreadRange) · \(Int((location.bookProgress * 100).rounded()))%"
                }
                return "\(location.sectionIndex + 1) / \(location.sectionCount) · \(Int((location.bookProgress * 100).rounded()))%"
            }
            return Self.formattedPageRange(
                pageIndex: currentPage,
                pageCount: pageCount,
                isTwoPage: store.readerDisplayMode == .twoPage
            )
        }
        let number = previewFraction == nil ? currentPage : previewPage
        let isTwoPage = previewFraction == nil && document.format == .pdf && isPDFTwoPageSpread
        let displaysAsBook = controller.primaryPDFView?.displaysAsBook ?? false
        let rangeText = Self.formattedPageRange(
            pageIndex: number,
            pageCount: pageCount,
            isTwoPage: isTwoPage,
            displaysAsBook: displaysAsBook
        )
        if isTwoPage {
            return rangeText
        }
        let label = controller.pdfPageLabel(pageIndex: number, documentID: document.id, in: store)
        let prefix = label.flatMap { $0 != String(number + 1) ? "(\($0)) " : nil } ?? ""
        return "\(prefix)\(rangeText)"
    }
    private var progressAccessibilityValue: String {
        if let location = epubLocation, previewFraction == nil {
            return "第 \(location.sectionIndex + 1) 章，\(location.sectionTitle)，章内第 \(location.viewportPageIndex + 1) 页，共 \(location.viewportPageCount) 页，全文 \(Int((location.bookProgress * 100).rounded()))%"
        }
        return "第 \(previewPage + 1) \(document.format == .epub ? "章" : "页")，共 \(pageCount) \(document.format == .epub ? "章" : "页")"
    }
    private var supportsScrubbing: Bool {
        document.format == .epub ? (pageCount > 1 || (epubLocation?.viewportPageCount ?? 1) > 1) : pageCount > 1
    }
    private var canGoBack: Bool {
        store.canNavigateReadingBack
    }
    private var canGoForward: Bool {
        store.canNavigateReadingForward
    }

    var body: some View {
        VStack(spacing: 3) {
            MN4HeadlessCompactHUDHost(palette: palette) {
                Button {
                    controller.pageJumpInputText = "\(currentPage + 1)"
                    controller.isPageJumpPopoverPresented = true
                } label: {
                    let badgeFill = MarginTokens.readerFloatingRailBadgeFill(
                        isDark: palette.isDark,
                        isHovered: isPagePillHovered
                    )
                    Text(badgeTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(MarginTokens.onAccentForeground.color)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 108, maxWidth: 184)
                        .frame(height: 22)
                        .background(
                            badgeFill.color,
                            in: RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .strokeBorder(
                                    MarginTokens.readerFloatingRailBadgeBorder(isDark: palette.isDark).color,
                                    lineWidth: MarginTokens.Stroke.hairline
                                )
                        )
                        .mn4Shadow(MarginTokens.Elevation.readerFloatingRailBadge(isDark: palette.isDark))
                        .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isPagePillHovered = $0 }
                .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.microHover, reduceMotion: reduceMotion), value: isPagePillHovered)
                .mn4ReaderPointingHand()
                .help(document.format == .epub ? "章节、章内页数与全文进度 · 点击跳转 (⌘G)" : "页码与阅读进度 · 点击跳转 (⌘G)")
                .accessibilityLabel(progressAccessibilityValue + "，输入页码或百分比")
                .accessibilityIdentifier("reader.progress.page")
            }
            .popover(isPresented: $controller.isPageJumpPopoverPresented, arrowEdge: .top) {
                pageJumpContent()
            }

            HStack(spacing: 10) {
                historyButton(back: true)

                ReaderProgressNativeSlider(
                    value: scrubbedFraction ?? currentFraction,
                    isEnabled: supportsScrubbing,
                    keyboardStep: document.format == .epub ? 0.01 : 1 / Double(max(1, pageCount - 1)),
                    trackColor: palette.secondaryText.nsColor.withAlphaComponent(palette.isDark ? 0.52 : 0.45),
                    knobColor: palette.secondaryText.nsColor.withAlphaComponent(palette.isDark ? 0.90 : 0.85),
                    valueDescription: progressAccessibilityValue,
                    onPreview: { fraction in
                        scrubDocumentID = document.id
                        scrubbedFraction = fraction
                    },
                    onCommit: { fraction in
                        let sourceID = scrubDocumentID ?? document.id
                        scrubbedFraction = nil
                        hoveredFraction = nil
                        scrubDocumentID = nil
                        guard sourceID == document.id, store.activeDocument?.id == document.id else { return }
                        commit(fraction)
                    },
                    onHover: { fraction in
                        guard scrubbedFraction == nil else { return }
                        hoveredFraction = fraction
                    },
                    onCancel: {
                        scrubbedFraction = nil
                        scrubDocumentID = nil
                    }
                )
                .frame(height: 22)

                historyButton(back: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .background(Color.clear)
        .mn4ReaderArrowCursor()
        .overlay(alignment: .topLeading) {
            if let previewFraction {
                GeometryReader { proxy in
                    let cardWidth: CGFloat = 164
                    let trackInset: CGFloat = 46
                    let usableWidth = max(0, proxy.size.width - trackInset * 2)
                    let proposedX = trackInset + usableWidth * ReaderPageNavigationModel.clampedFraction(previewFraction)
                    let centerX = min(max(cardWidth / 2 + 6, proposedX), max(cardWidth / 2 + 6, proxy.size.width - cardWidth / 2 - 6))
                    MN4HeadlessCompactHUDHost(palette: palette) {
                        ReaderProgressPreviewCard(
                            document: document,
                            pageIndex: previewPage,
                            chapterTitle: chapterTitle,
                            chapterFraction: document.format == .epub ? previewDestination.fraction : nil,
                            theme: store.theme,
                            preserveImageColors: store.darkModePreserveImageColors,
                            palette: palette
                        )
                        .frame(width: cardWidth)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .position(x: centerX, y: -116)
                }
                .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("reader.progress")
        .onChange(of: document.id) { _, _ in resetPreview() }
        .onChange(of: store.latestPulseJump?.id) { _, _ in hoveredFraction = nil }
        .onDisappear { resetPreview() }
    }

    private func resetPreview() {
        scrubbedFraction = nil
        hoveredFraction = nil
        scrubDocumentID = nil
    }

    private func commit(_ fraction: Double) {
        if document.format == .epub, let location = epubNavigation.location(for: document.id) {
            guard abs(location.bookProgress - fraction) > 0.0001 else { return }
            store.recordReadingJump(fromDocID: document.id, fromPage: currentPage)
            epubNavigation.seek(documentID: document.id, bookProgress: fraction)
        } else {
            let target = ReaderPageNavigationModel.pageIndex(fraction: fraction, pageCount: pageCount)
            if target != store.activePageIndex { controller.jumpToPage(target, in: store) }
        }
    }

    private func historyButton(back: Bool) -> some View {
        let isEnabled = back ? canGoBack : canGoForward
        return MN4HeadlessCompactHUDHost(palette: palette) {
            ReaderRailHistoryIconButton(
                systemName: back ? "chevron.left" : "chevron.right",
                isEnabled: isEnabled,
                palette: palette,
                reduceMotion: reduceMotion
            ) {
                if back { controller.navigateBack(in: store) }
                else { controller.navigateForward(in: store) }
                resetPreview()
            }
            .help(back ? "上一视图 (⌘[)" : "下一视图 (⌘])")
            .accessibilityLabel(back ? "返回上一阅读位置" : "前往下一阅读位置")
            .accessibilityIdentifier(back ? "reader.progress.back" : "reader.progress.forward")
        }
    }
}

@MainActor
private struct ReaderRailHistoryIconButton: View {
    let systemName: String
    let isEnabled: Bool
    let palette: MarginThemePalette
    let reduceMotion: Bool
    let action: () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        let circleFill = MarginTokens.readerFloatingRailCircleFill(
            isDark: palette.isDark,
            isEnabled: isEnabled,
            isHovered: isHovered
        )
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.0, weight: .bold))
                .foregroundStyle(
                    MarginTokens.onAccentForeground.withOpacity(isEnabled ? 0.96 : (palette.isDark ? 0.55 : 0.85)).color
                )
                .frame(width: 20, height: 20)
                .background(circleFill.color, in: Circle())
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.microHover, reduceMotion: reduceMotion), value: isHovered)
        .mn4ReaderPointingHand(enabled: isEnabled)
        .disabled(!isEnabled)
    }
}

@MainActor
private struct ReaderProgressPreviewCard: View {
    let document: MarginDocument
    let pageIndex: Int
    let chapterTitle: String?
    let chapterFraction: Double?
    let theme: ThemePreset
    let preserveImageColors: Bool
    let palette: MarginThemePalette
    @ObservedObject private var thumbnails = ReaderPageThumbnailCache.shared

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                palette.bookPageBg.color
                if let thumbnail = thumbnails.thumbnail(for: document.filePath, pageIndex: pageIndex,
                                                        theme: theme, preserveImageColors: preserveImageColors) {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else {
                    ProgressView().controlSize(.small).tint(palette.secondaryText.color)
                }
            }
            .frame(height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.divider.color, lineWidth: 0.5))
            if let chapterTitle, !chapterTitle.isEmpty {
                Text(chapterTitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
            }
            Text(chapterFraction.map { "第 \(pageIndex + 1) 章 · 章内 \(Int(($0 * 100).rounded()))%" }
                 ?? "第 \(pageIndex + 1) 页 / \(max(1, document.pageCount))")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.secondaryText.color)
        }
        .padding(8)
        .background(palette.cardElevatedBackground.color,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(palette.cardBorder.color, lineWidth: 0.5))
        .shadow(color: .black.opacity(palette.isDark ? 0.35 : 0.16), radius: 6, y: 2)
        .accessibilityIdentifier("reader.progress.preview")
        .background { ReaderProgressRegionMarker(identifier: "reader.progress.preview") }
    }
}

/// A native NSSlider retains continuous pointer tracking and keyboard/VoiceOver
/// semantics while the cell matches the reference's gray, unfilled hairline.
@MainActor
struct ReaderProgressNativeSlider: NSViewRepresentable {
    let value: Double
    let isEnabled: Bool
    let keyboardStep: Double
    let trackColor: NSColor
    let knobColor: NSColor
    let valueDescription: String
    let onPreview: (Double) -> Void
    let onCommit: (Double) -> Void
    let onHover: (Double?) -> Void
    let onCancel: () -> Void
    var vertical = false
    var identifier = "reader.progress.slider"
    var accessibilityLabel = "阅读进度"

    func makeNSView(context: Context) -> ReaderProgressSliderContainerNSView {
        let container = ReaderProgressSliderContainerNSView(frame: .zero)
        let slider = container.slider
        slider.cell = ReaderProgressSliderCell()
        slider.minValue = 0
        slider.maxValue = 1
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = slider
        slider.action = #selector(ReaderProgressSliderNSView.valueDidChange(_:))
        slider.identifier = NSUserInterfaceItemIdentifier(identifier)
        slider.setAccessibilityIdentifier(identifier)
        slider.setAccessibilityLabel(accessibilityLabel)
        updateNSView(container, context: context)
        return container
    }

    func updateNSView(_ container: ReaderProgressSliderContainerNSView, context: Context) {
        let slider = container.slider
        if !isEnabled { slider.cancelTracking() }
        slider.isEnabled = isEnabled
        slider.keyboardStep = keyboardStep
        slider.isVertical = vertical
        slider.reversesProgress = vertical
        slider.onPreview = { onPreview(vertical ? 1 - $0 : $0) }
        slider.onCommit = { onCommit(vertical ? 1 - $0 : $0) }
        slider.onHover = { value in onHover(value.map { vertical ? 1 - $0 : $0 }) }
        slider.onCancel = onCancel
        slider.setAccessibilityHelp(valueDescription)
        if !slider.isTrackingScrub {
            let fraction = ReaderPageNavigationModel.clampedFraction(value)
            slider.doubleValue = vertical ? 1 - fraction : fraction
        }
        if let cell = slider.cell as? ReaderProgressSliderCell {
            cell.railColor = trackColor
            cell.thumbColor = knobColor
        }
        slider.needsDisplay = true
    }

    static func dismantleNSView(_ container: ReaderProgressSliderContainerNSView, coordinator: ()) {
        let slider = container.slider
        slider.cancelTracking()
        slider.onPreview = nil
        slider.onCommit = nil
        slider.onHover = nil
        slider.onCancel = nil
    }
}

@MainActor
final class ReaderProgressSliderNSView: NSSlider {
    var keyboardStep: Double = 0.01
    var reversesProgress = false
    var onPreview: ((Double) -> Void)?
    var onCommit: ((Double) -> Void)?
    var onHover: ((Double?) -> Void)?
    var onCancel: (() -> Void)?
    private(set) var isTrackingScrub = false
    private var hoverTrackingArea: NSTrackingArea?
    private var scrubStartValue: Double?
    private var pointerGrabOffset: CGFloat = 0

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isEnabled {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                 options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                 owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) { if !isTrackingScrub { onHover?(nil) } }

    private func updateHover(_ event: NSEvent) {
        guard isEnabled, !isTrackingScrub else { return }
        let point = convert(event.locationInWindow, from: nil)
        onHover?(bounds.contains(point) ? nativeValue(at: point) : nil)
    }

    /// Use the same native knob centers that draw the control. Their order also
    /// handles a flipped vertical view without assuming an inset or direction.
    private func nativeValue(at point: CGPoint, grabOffset: CGFloat = 0) -> Double {
        guard let sliderCell = cell as? NSSliderCell else { return doubleValue }
        let original = sliderCell.doubleValue
        defer { sliderCell.doubleValue = original }
        sliderCell.doubleValue = minValue
        let minimumKnob = sliderCell.knobRect(flipped: isFlipped)
        sliderCell.doubleValue = maxValue
        let maximumKnob = sliderCell.knobRect(flipped: isFlipped)
        let start = isVertical ? minimumKnob.midY : minimumKnob.midX
        let end = isVertical ? maximumKnob.midY : maximumKnob.midX
        let coordinate = (isVertical ? point.y : point.x) - grabOffset
        guard start.isFinite, end.isFinite, coordinate.isFinite,
              abs(end - start) > 0.001 else { return doubleValue }
        let fraction = ReaderPageNavigationModel.clampedFraction(Double((coordinate - start) / (end - start)))
        return minValue + fraction * (maxValue - minValue)
    }

    private func previewPointer(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        doubleValue = ReaderPageNavigationModel.clampedFraction(nativeValue(at: point, grabOffset: pointerGrabOffset))
        needsDisplay = true
        onPreview?(doubleValue)
    }

    // Keep tracking in the normal responder event stream. NSSlider's nested
    // tracking loop consults hardware button state and cannot receive local
    // hidden-window drags reliably; these callbacks also keep hover/layout live.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !isTrackingScrub else { return }
        _ = window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let knob = (cell as? NSSliderCell)?.knobRect(flipped: isFlipped) ?? .zero
        pointerGrabOffset = knob.contains(point)
            ? (isVertical ? point.y - knob.midY : point.x - knob.midX) : 0
        scrubStartValue = doubleValue
        isTrackingScrub = true
        onHover?(nil)
        previewPointer(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingScrub else { return }
        guard isEnabled else { cancelTracking(); return }
        previewPointer(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingScrub else { return }
        guard isEnabled else { cancelTracking(); return }
        previewPointer(event)
        isTrackingScrub = false
        scrubStartValue = nil
        pointerGrabOffset = 0
        onCommit?(ReaderPageNavigationModel.clampedFraction(doubleValue))
    }

    @objc func valueDidChange(_ sender: NSSlider) {
        guard isEnabled else { return }
        let value = ReaderPageNavigationModel.clampedFraction(doubleValue)
        onPreview?(value)
        if !isTrackingScrub { onCommit?(value) }
    }

    func cancelTracking() {
        guard isTrackingScrub else { return }
        isTrackingScrub = false
        if let scrubStartValue { doubleValue = scrubStartValue }
        scrubStartValue = nil
        pointerGrabOffset = 0
        needsDisplay = true
        onCancel?()
    }

    private func adjust(by delta: Double) {
        guard isEnabled else { return }
        doubleValue = ReaderPageNavigationModel.clampedFraction(doubleValue + (reversesProgress ? -delta : delta))
        onCommit?(doubleValue)
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123: adjust(by: -keyboardStep)
        case 124: adjust(by: keyboardStep)
        case 125: adjust(by: reversesProgress ? keyboardStep : -keyboardStep)
        case 126: adjust(by: reversesProgress ? -keyboardStep : keyboardStep)
        case 116: adjust(by: -keyboardStep * 10)
        case 121: adjust(by: keyboardStep * 10)
        case 115: adjust(by: -1)
        case 119: adjust(by: 1)
        case 53: cancelTracking(); onHover?(nil)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard isEnabled else { return false }
        adjust(by: keyboardStep)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard isEnabled else { return false }
        adjust(by: -keyboardStep)
        return true
    }
}

private final class ReaderProgressSliderCell: NSSliderCell {
    var railColor = NSColor.secondaryLabelColor
    var thumbColor = NSColor.secondaryLabelColor

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        railColor.setFill()
        let rail = isVertical
            ? NSRect(x: rect.midX - 0.5, y: rect.minY, width: 1, height: rect.height)
            : NSRect(x: rect.minX, y: rect.midY - 0.5, width: rect.width, height: 1)
        NSBezierPath(rect: rail).fill()
    }

    override func knobRect(flipped: Bool) -> NSRect {
        let original = super.knobRect(flipped: flipped)
        if isVertical {
            // Official MN4 immersive right-edge locator uses an elongated vertical pill.
            return NSRect(x: original.midX - 4.0, y: original.midY - 14.0, width: 8.0, height: 28.0)
        }
        return NSRect(x: original.midX - 7.5, y: original.midY - 7.5, width: 15, height: 15)
    }

    override func drawKnob(_ knobRect: NSRect) {
        thumbColor.withAlphaComponent(thumbColor.alphaComponent * (isEnabled ? 1 : 0.45)).setFill()
        if isVertical {
            NSBezierPath(roundedRect: knobRect, xRadius: knobRect.width * 0.5, yRadius: knobRect.width * 0.5).fill()
        } else {
            NSBezierPath(ovalIn: knobRect).fill()
        }
    }
}
