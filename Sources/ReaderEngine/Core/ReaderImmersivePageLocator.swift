import SwiftUI
import MarginCore

/// Immersive mode has a separate, fading vertical locator instead of leaving the
/// classic horizontal footer visible over the floating bottom mode capsule.
@MainActor
struct ReaderImmersivePageLocator: View {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: ReaderCoreController
    let document: MarginDocument
    @ObservedObject private var epubNavigation = EPUBReaderNavigationCenter.shared
    @State private var scrubFraction: Double?
    @State private var hoverFraction: Double?
    @State private var isHovered = false
    @State private var isRecentlyActive = true
    @State private var activityRevision: UInt64 = 0
    @State private var scrubDocumentID: String?

    private var palette: MarginThemePalette { store.palette }
    private var count: Int { max(1, document.pageCount) }
    private var currentPage: Int { min(count - 1, max(0, store.activePageIndex)) }
    private var epubLocation: EPUBReadingLocation? {
        document.format == .epub ? epubNavigation.location(for: document.id) : nil
    }
    private var currentFraction: Double {
        epubLocation?.bookProgress ?? ReaderPageNavigationModel.fraction(pageIndex: currentPage, pageCount: count)
    }
    private var previewFraction: Double { scrubFraction ?? hoverFraction ?? currentFraction }
    private var isActive: Bool { isHovered || scrubFraction != nil || isRecentlyActive }
    private var enabled: Bool { count > 1 || (epubLocation?.viewportPageCount ?? 1) > 1 }

    private var counterText: String {
        if document.format == .epub,
           let destination = epubNavigation.destination(documentID: document.id, bookProgress: previewFraction) {
            return "\(destination.sectionIndex + 1) / \(count) · \(Int((previewFraction * 100).rounded()))%"
        }
        let page = ReaderPageNavigationModel.pageIndex(fraction: previewFraction, pageCount: count)
        return "\(page + 1) / \(count)"
    }

    var body: some View {
        GeometryReader { proxy in
            let trackHeight = max(48, min(320, proxy.size.height - 180))
            let trackTop = (proxy.size.height - trackHeight) / 2
            ReaderProgressNativeSlider(
                value: scrubFraction ?? currentFraction,
                isEnabled: enabled,
                keyboardStep: document.format == .epub ? 0.01 : 1 / Double(max(1, count - 1)),
                trackColor: .clear,
                knobColor: palette.secondaryText.nsColor.withAlphaComponent(isActive ? 0.88 : 0.0),
                valueDescription: counterText,
                onPreview: { fraction in
                    scrubDocumentID = document.id
                    scrubFraction = fraction
                    wake()
                },
                onCommit: { fraction in
                    let source = scrubDocumentID ?? document.id
                    scrubDocumentID = nil
                    scrubFraction = nil
                    hoverFraction = nil
                    guard source == document.id, store.activeDocument?.id == document.id else { return }
                    commit(fraction)
                    wake()
                },
                onHover: { fraction in
                    hoverFraction = fraction
                    if fraction != nil { wake() }
                },
                onCancel: {
                    scrubFraction = nil
                    scrubDocumentID = nil
                    wake()
                },
                vertical: true,
                identifier: "reader.immersive.locator.slider",
                accessibilityLabel: "沉浸阅读进度"
            )
            .frame(width: 22, height: trackHeight)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)

            if scrubFraction != nil || hoverFraction != nil {
                MN4HeadlessCompactHUDHost(palette: palette) {
                Text(counterText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 64, minHeight: 26)
                    .background(Color.black.opacity(0.55), in: Capsule())
                }
                    .position(x: -48, y: trackTop + trackHeight * previewFraction)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("reader.immersive.locator.page")
            }
        }
        .onHover { hovering in
            isHovered = hovering
            if !hovering { hoverFraction = nil }
            wake()
        }
        .onChange(of: currentFraction) { _, _ in wake() }
        .onChange(of: document.id) { _, _ in
            scrubFraction = nil
            hoverFraction = nil
            scrubDocumentID = nil
            wake()
        }
        .task(id: activityRevision) {
            do { try await Task.sleep(for: .seconds(1.8)) }
            catch { return }
            guard !isHovered, scrubFraction == nil else { return }
            withAnimation(.easeOut(duration: 0.35)) { isRecentlyActive = false }
        }
        .accessibilityIdentifier("reader.immersive.locator")
    }

    private func wake() {
        isRecentlyActive = true
        activityRevision &+= 1
    }

    private func commit(_ fraction: Double) {
        if let location = epubLocation {
            guard abs(location.bookProgress - fraction) > 0.0001 else { return }
            store.recordReadingJump(fromDocID: document.id, fromPage: currentPage)
            epubNavigation.seek(documentID: document.id, bookProgress: fraction)
        } else {
            let page = ReaderPageNavigationModel.pageIndex(fraction: fraction, pageCount: count)
            if page != currentPage { controller.jumpToPage(page, in: store) }
        }
    }
}
