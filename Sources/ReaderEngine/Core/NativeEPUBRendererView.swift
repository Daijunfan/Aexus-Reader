import SwiftUI
import AppKit
import CoreImage
import MarginCore

// MARK: - Bounded Shared Rich Text Render Cache

@MainActor
enum RichTextRenderCache {
    static let shared = ReaderAttributedContentCache<NSAttributedString>(capacity: 12, megabytes: 16) { $0 }
}

@MainActor
final class ReaderAttributedContentCache<Value> {
    private struct Entry {
        let key: String
        let value: Value
        let cost: Int
    }
    private var entries: [Entry] = []
    private var totalCost = 0
    private let capacity: Int
    private let byteBudget: Int
    private let text: (Value) -> NSAttributedString
    private var lastAccess = ProcessInfo.processInfo.systemUptime
    private var idleTimer: Timer?

    init(capacity: Int, megabytes: Int, text: @escaping (Value) -> NSAttributedString) {
        self.capacity = capacity
        self.byteBudget = megabytes * 1024 * 1024
        self.text = text
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, ProcessInfo.processInfo.systemUptime - self.lastAccess > 60 else { return }
                self.entries.removeAll()
                self.totalCost = 0
            }
        }
    }

    func getOrBuild(key: String, builder: () -> Value) -> Value {
        lastAccess = ProcessInfo.processInfo.systemUptime
        if let index = entries.firstIndex(where: { $0.key == key }) {
            let hit = entries.remove(at: index)
            entries.append(hit)
            return hit.value
        }
        let built = builder()
        let attributed = text(built)
        var cost = Double(attributed.length) * 8
        guard cost <= Double(byteBudget) else { return built }
        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length)) { value, _, stop in
            guard let image = (value as? NSTextAttachment)?.image else { return }
            let pixels = image.representations.reduce(0.0) { sum, rep in
                sum + Double(max(0, rep.pixelsWide)) * Double(max(0, rep.pixelsHigh))
            }
            cost += 4 * max(pixels, Double(max(0, image.size.width) * max(0, image.size.height)))
            if cost > Double(byteBudget) { stop.pointee = true }
        }
        guard cost <= Double(byteBudget) else { return built }
        let bytes = Int(cost)
        while entries.count >= capacity || totalCost + bytes > byteBudget {
            totalCost -= entries.removeFirst().cost
        }
        entries.append(Entry(key: key, value: built, cost: bytes))
        totalCost += bytes
        return built
    }
}

/// File identity is independent of mutable document titles and reading progress.
public struct NativeReaderSourceVersion: Equatable, Sendable {
    let byteCount: Int
    let modifiedAt: Date?
    let inode: UInt64
    let device: UInt64

    init?(revision: ReaderDocumentSourceRevision) {
        guard case let .present(size, modificationTime, inode, device) = revision else { return nil }
        byteCount = Int(clamping: size)
        modifiedAt = Date(timeIntervalSinceReferenceDate: modificationTime)
        self.inode = inode
        self.device = device
    }

    public init?(url: URL) {
        self.init(revision: ReaderDocumentSourceRevision.read(filePath: url.path))
    }

    public var cacheIdentity: String {
        "\(byteCount)|\(modifiedAt?.timeIntervalSinceReferenceDate ?? 0)|\(inode)|\(device)"
    }
}

/// Materializes attachments at their displayed resolution. A drawing-handler
/// NSImage would retain its full-size source while reporting only the small size.
@MainActor
enum NativeReaderImageRasterizer {
    static func rasterize(_ source: NSImage, size: NSSize) -> NSImage? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        let scale = min(2, 4096 / max(size.width, size.height))
        let width = max(1, Int(ceil(size.width * scale)))
        let height = max(1, Int(ceil(size.height * scale)))
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32
        ) else { return nil }
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        let image = NSImage(size: size)
        image.cacheMode = .never
        image.addRepresentation(bitmap)
        return image
    }
}

/// Notes belong to persisted excerpts; an optional study card mirrors the same note.
@MainActor
enum ReaderExcerptCommentPersistence {
    @discardableResult
    static func append(_ comment: String, to excerpt: Excerpt, store: MarginWorkspaceStore) -> Bool {
        let clean = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let current = store.database.getExcerpt(id: excerpt.id) else { return false }
        let previous = current.commentText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let combined = previous.isEmpty ? clean : previous + "\n\n" + clean
        guard store.updateExcerptComment(excerptID: current.id, comment: combined) else { return false }

        if case .studySet = store.activeRoute,
           let nodeID = current.linkedNodeID,
           var node = store.nodes.first(where: { $0.id == nodeID }),
           node.comments.last?.content != clean {
            let isLatex = clean.contains("$") || clean.contains("\\frac") || clean.contains("\\sum")
            node.comments.append(CommentBlock(kind: isLatex ? .latex : .markdown, content: clean))
            store.updateNode(node)
        }
        return true
    }
}

// MARK: - Zero-WebView Native AppKit/SwiftUI EPUB Reader (`NativeEPUBRendererView`)

struct EPUBContinuousSectionSpan: Equatable, Sendable {
    let sectionIndex: Int
    let globalUTF16Range: NSRange
}

private final class EPUBContinuousBookDocument {
    let attributedString: NSAttributedString
    let sectionSpans: [EPUBContinuousSectionSpan]

    init(attributedString: NSAttributedString, sectionSpans: [EPUBContinuousSectionSpan]) {
        self.attributedString = attributedString
        self.sectionSpans = sectionSpans
    }

    func sectionIndex(forGlobalUTF16Offset offset: Int) -> Int {
        guard !sectionSpans.isEmpty else { return 0 }
        var lo = 0
        var hi = sectionSpans.count - 1
        var ans = 0
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if sectionSpans[mid].globalUTF16Range.location <= offset {
                ans = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return sectionSpans[ans].sectionIndex
    }

    func span(forSectionIndex sectionIndex: Int) -> EPUBContinuousSectionSpan? {
        guard sectionSpans.indices.contains(sectionIndex) else { return nil }
        return sectionSpans[sectionIndex]
    }

    func localRange(forGlobalRange range: NSRange) -> (sectionIndex: Int, localRange: NSRange)? {
        let secIdx = sectionIndex(forGlobalUTF16Offset: range.location)
        guard let span = span(forSectionIndex: secIdx) else { return nil }
        let localStart = max(0, range.location - span.globalUTF16Range.location)
        let maxLen = max(0, span.globalUTF16Range.length - localStart)
        let localLen = min(range.length, maxLen)
        return (secIdx, NSRange(location: localStart, length: localLen))
    }

    func globalRange(sectionIndex: Int, localRange: NSRange) -> NSRange? {
        guard let span = span(forSectionIndex: sectionIndex) else { return nil }
        let clampedLoc = min(max(0, localRange.location), span.globalUTF16Range.length)
        let clampedLen = min(max(0, localRange.length), span.globalUTF16Range.length - clampedLoc)
        return NSRange(location: span.globalUTF16Range.location + clampedLoc, length: clampedLen)
    }

    func globalStartOffset(forSectionIndex sectionIndex: Int) -> Int {
        span(forSectionIndex: sectionIndex)?.globalUTF16Range.location ?? 0
    }
}

private final class EPUBContinuousScrollSyncBox {
    @MainActor private static let cache = ReaderAttributedContentCache<EPUBContinuousBookDocument>(capacity: 8, megabytes: 32) { $0.attributedString }
    private var latestKey: String?
    private(set) var latestContinuousDoc: EPUBContinuousBookDocument?
    var lastScrollReportedSection: Int?
    var lastAppliedPulseJumpPage: Int?
    var pendingContinuousPulseJump: PulseJumpRequest?

    @MainActor
    func document(key: String, builder: () -> EPUBContinuousBookDocument) -> EPUBContinuousBookDocument {
        if latestKey == key, let latestContinuousDoc { return latestContinuousDoc }
        let document = Self.cache.getOrBuild(key: key, builder: builder)
        latestKey = key
        latestContinuousDoc = document
        return document
    }

    func clearDocument() {
        latestKey = nil
        latestContinuousDoc = nil
    }
}

private extension EPUBSection {
    var isCoverOnly: Bool {
        blocks.count <= 4
            && blocks.contains { if case .image = $0.kind { return true }; return false }
            && plainText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(201).count <= 200
    }
}

private struct EPUBFootnotePreview: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let bodyText: String
    let targetSectionIndex: Int
    let targetAnchorText: String
}

public struct NativeEPUBRendererView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject private var annotationSession = ReaderAnnotationSessionController.shared
    @AppStorage("mn4.readerPenBoxDockEdge") private var savedReaderPenBoxDockEdge: String = "top"
    public let document: MarginDocument
    public var isPrimaryPane: Bool
    public var searchQuery: String
    public var onTOCLoaded: (([TOCItem]) -> Void)?

    @State private var book: EPUBBook? = nil
    @State private var sourceRevision = UUID()
    @State private var indexingTask: Task<Void, Never>? = nil
    @State private var sourceProbeTask: Task<Void, Never>?
    @State private var sourceProbeID: UUID?
    @State private var sourceReloadGeneration: UInt64 = 0
    @State private var isMounted = false
    @State private var localSectionIndex: Int
    @State private var isLoading: Bool = true
    @State private var showLoadingSpinner: Bool = false
    @State private var loadingSpinnerTask: Task<Void, Never>? = nil
    @State private var loadError: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTextSnippet: String = ""
    @State private var selectedExistingExcerptID: String? = nil
    @State private var selectedSectionIndex: Int? = nil
    @State private var selectedUTF16Range: NSRange?
    @State private var activeFootnotePreview: EPUBFootnotePreview? = nil
    @State private var continuousSyncBox = EPUBContinuousScrollSyncBox()
    @State private var scrollTargetUTF16Range: NSRange?
    @State private var scrollTargetGeometryAnchor: ReaderTextGeometryAnchor?
    @State private var renderedTextIdentity: EPUBRenderedTextIdentity?
    @State private var pendingGeometryJump: PulseJumpRequest?
    @State private var selectionAnchorRect: CGRect = .zero
    @State private var activePulseID: UUID? = nil
    @State private var resolvedPulseRect: CGRect? = nil
    @State private var scrollTargetSubstring: String = ""
    @State private var scrollTargetTrigger: UUID = UUID()
    @State private var clearSelectionToken: UUID = UUID()
    @State private var viewportStartScrollTrigger: UUID? = nil
    @State private var viewportEndScrollTrigger: UUID? = nil
    @State private var isMarginExtendEnabled: Bool = false
    @State private var loadedSourceVersion: NativeReaderSourceVersion?
    @State private var savedReadingPosition: EPUBSavedReadingPosition?
    @State private var viewportSeekFraction: Double?
    @State private var viewportSeekTrigger: UUID?
    @State private var viewportStepDirection: Int = 0
    @State private var viewportStepTrigger: UUID?
    @State private var handledNavigationRequest: UUID?
    @State private var positionPersistence = EPUBReadingPositionPersistence()

    public init(
        store: MarginWorkspaceStore,
        document: MarginDocument,
        isPrimaryPane: Bool = true,
        searchQuery: String = "",
        onTOCLoaded: (([TOCItem]) -> Void)? = nil
    ) {
        self.store = store
        self.document = document
        self.isPrimaryPane = isPrimaryPane
        self.searchQuery = searchQuery
        self.onTOCLoaded = onTOCLoaded
        self._localSectionIndex = State(initialValue: max(0, document.currentPage))
    }

    private var isEffectivePrimaryPane: Bool {
        isPrimaryPane && store.activeDocument?.id == document.id
    }

    private var currentSectionIndex: Int {
        guard let book, !book.sections.isEmpty else { return 0 }
        if isEffectivePrimaryPane {
            return min(max(0, store.activePageIndex), book.sections.count - 1)
        }
        return min(max(0, localSectionIndex), book.sections.count - 1)
    }

    private func textVerticalInset(for typography: EPUBTypographySettings) -> CGFloat {
        guard store.isReaderImmersive else {
            return document.smartCropEnabled ? 24 : max(24, min(56, typography.margin * 0.8))
        }
        let normalInset = max(68, typography.margin * 0.8)
        let effectiveDock = ReaderSnapshotRenderingContext.penBoxDockOverride?.rawValue ?? savedReaderPenBoxDockEdge
        let showsPalette = annotationSession.isPenBoxPinnedVisible
            || [.pen, .highlighter, .eraser, .shapeRect, .shapeArrow].contains(store.readerToolMode)
        guard showsPalette, effectiveDock == "top" else { return normalInset }
        // ReaderCore places the immersive pen box below its 76pt header clearance.
        // Its top docking inset is xs; its HUD wrapper adds 5pt on each side.
        // Keep the first heading below the whole capsule with one md text gap.
        let headerClearance: CGFloat = 76
        let capsuleWrapperPadding: CGFloat = 5 * 2
        let writingInset = headerClearance + MarginTokens.Spacing.xs
            + MarginTokens.floatingToolCapsuleHeight + capsuleWrapperPadding + MarginTokens.Spacing.md
        return max(normalInset, writingInset)
    }

    public var body: some View {
        let palette = store.palette
        let paperBg = PDFThemeFilterPipeline.paperBackgroundRGBA(for: store.theme)
        let typography = EPUBTypographySettings(store: store)

        GeometryReader { viewportGeo in
            ZStack(alignment: .topLeading) {
                palette.readerBackdrop.color
                    .ignoresSafeArea()

                if isLoading {
                    if showLoadingSpinner {
                        VStack(spacing: MarginTokens.Spacing.md) {
                            ProgressView()
                                .controlSize(.regular)
                            Text("正在解析离线 EPUB 章节…")
                                .font(MarginTokens.Typography.toolbarItem())
                                .foregroundStyle(palette.secondaryText.color)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                } else if let loadError {
                    VStack(spacing: MarginTokens.Spacing.sm) {
                        MarginMN4Icon(.studySegmentReader, size: MarginTokens.emptyStateIconSize)
                            .foregroundStyle(palette.mutedText.color)
                        Text(loadError)
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    .padding(MarginTokens.Spacing.section)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let book, !book.sections.isEmpty {
                    let sec = book.sections[currentSectionIndex]
                    let docID = document.id
                    let secIdx = currentSectionIndex
                    let isContinuousBook = store.readerDisplayMode == .continuous && book.sections.count > 1
                    let renderedSourceIdentity = loadedSourceVersion?.cacheIdentity ?? ""
                    let allDocExcerpts: [Excerpt] = store.excerpts.filter { $0.documentID == docID }
                    let pageExcerpts: [Excerpt] = allDocExcerpts.filter { $0.pageIndex == secIdx }
                    let zoomPct = Int((store.readerZoomScale * 100).rounded())
                    let inset = document.smartCropEnabled ? min(26, typography.margin) : typography.margin
                    let paperWidth = CGFloat(820.0 * max(0.80, min(1.85, store.readerZoomScale)))
                    let extendedWidth = isMarginExtendEnabled ? min(228, max(168, viewportGeo.size.width * 0.28)) : 0
                    let readerWidth = max(200, viewportGeo.size.width - extendedWidth)
                    let pageWidth = store.readerDisplayMode == .twoPage ? max(100, (readerWidth - 46) * 0.5) : min(paperWidth, readerWidth - 36)
                    let contentInset = store.readerDisplayMode == .twoPage ? min(inset, max(16, pageWidth * 0.16)) : inset
                    let contentWidth = max(80, pageWidth - contentInset * 2)
                    let coverHasCaptionText = book.sections.first?.plainText.rangeOfCharacter(from: .whitespacesAndNewlines.inverted) != nil
                    let epubBottomInset: CGFloat = store.readerShowsProgress && !store.isReaderImmersive ? 16 : 0
                    let coverImageMaxHeight: CGFloat = max(120, viewportGeo.size.height - epubBottomInset - (2 * textVerticalInset(for: typography)) - (coverHasCaptionText ? 110 : 32))
                    let imageMaxHeight: CGFloat = (store.readerDisplayMode == .twoPage || sec.isCoverOnly)
                        ? coverImageMaxHeight
                        : CGFloat.greatestFiniteMagnitude
                    let livePosition = EPUBReaderNavigationCenter.shared.location(for: document.id)
                    let cacheImgH = (imageMaxHeight.isFinite && imageMaxHeight < 100_000) ? Int(imageMaxHeight.rounded()) : 0
                    let coverCacheImgH = Int(coverImageMaxHeight.rounded())

                    // Base continuous book cache excludes `contentMutationRevision` & excerpt count so
                    // highlighting/recoloring/undoing updates attributes surgically in-place (<2ms, 0 ZIP rebuilds!).
                    let continuousBaseCacheKey = "\(docID)#continuous|source:\(sourceRevision)|t:\(store.theme.rawValue)|img:\(store.darkModePreserveImageColors)|z:\(zoomPct)|type:\(typography.cacheKey)|w:\(Int(contentWidth.rounded()))|ch:\(coverCacheImgH)|q:\(searchQuery)"
                    let continuousDoc: EPUBContinuousBookDocument? = isContinuousBook ? continuousSyncBox.document(
                        key: continuousBaseCacheKey
                    ) {
                        buildContinuousBookDocument(
                            book: book,
                            palette: palette,
                            paperBackground: paperBg,
                            theme: store.theme,
                            preserveImageColors: store.darkModePreserveImageColors,
                            zoomScale: store.readerZoomScale,
                            typography: typography,
                            contentWidth: contentWidth,
                            coverImageMaxHeight: coverImageMaxHeight,
                            searchQuery: searchQuery
                        )
                    } : nil
                    let _ = {
                        if continuousDoc == nil { continuousSyncBox.clearDocument() }
                        if continuousDoc != nil, let deferred = continuousSyncBox.pendingContinuousPulseJump {
                            continuousSyncBox.pendingContinuousPulseJump = nil
                            DispatchQueue.main.async {
                                applyEPUBPulseJump(deferred)
                            }
                        }
                    }()

                    let continuousHighlightKey = isContinuousBook
                        ? "hl|\(store.contentMutationRevision)|\(allDocExcerpts.count)|\(store.readerShowsAnnotations)|\(store.recallMaskEnabled)|\(store.theme.rawValue)"
                        : ""
                    let epubCacheKey = isContinuousBook
                        ? continuousBaseCacheKey
                        : "\(docID)#\(secIdx)|source:\(sourceRevision)|t:\(store.theme.rawValue)|img:\(store.darkModePreserveImageColors)|z:\(zoomPct)|type:\(typography.cacheKey)|w:\(Int(contentWidth.rounded()))|h:\(cacheImgH)|q:\(searchQuery)|r:\(store.recallMaskEnabled)|annotations:\(store.readerShowsAnnotations)|rev:\(store.contentMutationRevision)|ex:\(pageExcerpts.count)"
                    let cachedAttr: NSAttributedString = continuousDoc?.attributedString ?? RichTextRenderCache.shared.getOrBuild(key: epubCacheKey) {
                        buildSectionAttributedString(
                            section: sec,
                            archive: book.archive,
                            excerpts: store.readerShowsAnnotations ? pageExcerpts : [],
                            palette: palette,
                            paperBackground: paperBg,
                            theme: store.theme,
                            preserveImageColors: store.darkModePreserveImageColors,
                            zoomScale: store.readerZoomScale,
                            typography: typography,
                            contentWidth: contentWidth,
                            imageMaxHeight: imageMaxHeight,
                            searchQuery: searchQuery,
                            recallMaskEnabled: store.recallMaskEnabled
                        )
                    }

                    let initialOffset: Int? = if let continuousDoc {
                        if let saved = savedReadingPosition {
                            continuousDoc.globalStartOffset(forSectionIndex: saved.sectionIndex) + saved.characterOffset
                        } else if secIdx > 0 {
                            continuousDoc.globalStartOffset(forSectionIndex: secIdx)
                        } else {
                            nil
                        }
                    } else {
                        livePosition?.sectionIndex == secIdx ? livePosition?.characterOffset
                            : (savedReadingPosition?.sectionIndex == secIdx ? savedReadingPosition?.characterOffset : nil)
                    }
                    let initialFraction: Double? = isContinuousBook
                        ? nil
                        : (livePosition?.sectionIndex == secIdx ? livePosition?.sectionProgress
                            : (savedReadingPosition?.sectionIndex == secIdx ? savedReadingPosition?.fraction : nil))

                    VStack(spacing: 0) {

                        HStack(spacing: 0) {
                            ZStack {
                                NativeEPUBTextSheet(sheet: NativeRichTextSelectableSheet(
                                    attributedContent: cachedAttr,
                                    contentCacheKey: epubCacheKey,
                                    paperColor: paperBg.nsColor,
                                    backdropColor: palette.readerBackdrop.nsColor,
                                    paperBorderColor: palette.divider.nsColor,
                                    horizontalInset: inset,
                                    verticalInset: textVerticalInset(for: typography),
                                    bottomReadingInset: epubBottomInset,
                                    preferredMaxPaperWidth: paperWidth,
                                    isSmartCropped: document.smartCropEnabled,
                                    documentID: document.id,
                                    readerSourceIdentity: renderedSourceIdentity,
                                    pageIndex: currentSectionIndex,
                                    readerToolMode: store.readerToolMode,
                                    readerDisplayMode: store.readerDisplayMode,
                                    readerBrightness: store.readerBrightness,
                                    nativeIdentifier: "reader.epub.text",
                                    sectionIdentity: isContinuousBook ? "\(document.id)#continuous" : "\(document.id)#\(currentSectionIndex)",
                                    clearSelectionToken: clearSelectionToken,
                                    scrollToSubstring: scrollTargetSubstring,
                                    scrollToCharacterRange: scrollTargetUTF16Range,
                                    scrollToGeometryAnchor: scrollTargetGeometryAnchor,
                                    scrollTrigger: scrollTargetTrigger,
                                    scrollToStartTrigger: viewportStartScrollTrigger,
                                    scrollToEndTrigger: viewportEndScrollTrigger,
                                    initialCharacterOffset: initialOffset,
                                    initialScrollFraction: initialFraction,
                                    scrollToFraction: viewportSeekFraction,
                                    scrollToFractionTrigger: viewportSeekTrigger,
                                    viewportStepDirection: viewportStepDirection,
                                    viewportStepTrigger: viewportStepTrigger,
                                    onViewportChanged: { metrics in
                                        if let continuousDoc {
                                            publishContinuousReadingLocation(metrics, continuousDoc: continuousDoc, book: book)
                                        } else {
                                            publishReadingLocation(metrics, section: sec, book: book)
                                        }
                                    },
                                    onTextSourceFingerprintChanged: { length, digest in
                                        receiveRenderedTextIdentity(sectionIndex: sec.index, utf16Length: length,
                                                                    digest: digest, sourceIdentity: renderedSourceIdentity)
                                    },
                                    onViewportBoundary: isContinuousBook ? nil : { delta in
                                        let next = min(max(0, currentSectionIndex + delta), book.sections.count - 1)
                                        guard next != currentSectionIndex else { return }
                                        viewportStartScrollTrigger = delta > 0 ? UUID() : nil
                                        viewportEndScrollTrigger = delta < 0 ? UUID() : nil
                                        stepSection(delta, total: book.sections.count)
                                    },
                                    onOpenLink: { href, charIndex in
                                        openEPUBLink(href, from: sec, clickedCharIndex: charIndex, continuousDoc: continuousDoc)
                                    },
                                    onResolveSelectionSectionAndRange: { globalRange in
                                        if let continuousDoc, let mapped = continuousDoc.localRange(forGlobalRange: globalRange) {
                                            return (mapped.sectionIndex, mapped.localRange, loadedSourceVersion)
                                        }
                                        return (currentSectionIndex, globalRange, loadedSourceVersion)
                                    },
                                    continuousHighlightKey: continuousHighlightKey,
                                    continuousExcerpts: isContinuousBook ? allDocExcerpts : [],
                                    continuousSectionSpans: continuousDoc?.sectionSpans ?? [],
                                    continuousShowAnnotations: store.readerShowsAnnotations,
                                    continuousRecallMask: store.recallMaskEnabled,
                                    continuousTheme: store.theme,
                                    continuousSourceVersion: loadedSourceVersion,
                                    continuousDatabase: isContinuousBook ? store.database : nil,
                                    onSelectionRangeChanged: { range in
                                        if let continuousDoc, let mapped = continuousDoc.localRange(forGlobalRange: range) {
                                            selectedSectionIndex = mapped.sectionIndex
                                            selectedUTF16Range = mapped.localRange
                                        } else {
                                            selectedSectionIndex = currentSectionIndex
                                            selectedUTF16Range = range
                                        }
                                    },
                                    onSelectionChanged: { selected, anchor in
                                        selectedTextSnippet = selected
                                        selectionAnchorRect = anchor
                                        if selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            selectedExistingExcerptID = nil
                                            selectedSectionIndex = nil
                                        }
                                    },
                                    onClickedExistingExcerptID: { exID in
                                        selectedExistingExcerptID = exID
                                        // Single source of truth: FloatingTextExcerptBar handles EPUB excerpts,
                                        // so never also populate pendingSelection (which would mount a second competing bar).
                                        if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                                            ReaderAnnotationSessionController.shared.pendingSelection = nil
                                        }
                                        if let ex = store.excerpts.first(where: { $0.id == exID }) {
                                            selectedSectionIndex = ex.pageIndex
                                            if !store.isDocumentReaderVisible, let nodeID = ex.linkedNodeID {
                                                _ = store.focusLinkedMindMapNodeGently(nodeID)
                                            }
                                        }
                                    },
                                    onClearSelectionState: {
                                        selectedTextSnippet = ""
                                        selectedExistingExcerptID = nil
                                        selectedSectionIndex = nil
                                        selectionAnchorRect = .zero
                                    },
                                    onResolvedPulseRectInSheet: { rect, triggerID in
                                        guard triggerID == scrollTargetTrigger else { return }
                                        resolvedPulseRect = rect
                                        activePulseID = triggerID
                                    }
                                ))

                                if let makeOverlay = ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay {
                                    makeOverlay(store, document, nil)
                                }

                                if let pulse = activePulseID {
                                    GeometryReader { geo in
                                        let target = resolvedPulseRect ?? CGRect(
                                            x: max(40, geo.size.width * 0.12),
                                            y: max(48, geo.size.height * 0.24),
                                            width: max(180, geo.size.width * 0.76),
                                            height: 58
                                        )
                                        PDFPulseHighlighter(
                                            targetRect: target,
                                            colorIndex: store.activeColorIndex,
                                            pageLabel: "章节 \(currentSectionIndex + 1)",
                                            triggerID: pulse
                                        )
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            // MN4 Page Margin Expansion (`Extend` / 页边留白) Card Gutter
                            if isMarginExtendEnabled {
                                ReaderMarginExtendGutterView(
                                    store: store,
                                    documentID: document.id,
                                    pageIndex: currentSectionIndex,
                                    paperColor: paperBg.color,
                                    excerpts: pageExcerpts,
                                    sectionLabel: "章节 \(currentSectionIndex + 1)"
                                )
                                .frame(width: min(228, max(168, viewportGeo.size.width * 0.28)))
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }

                    }
                }

                // Authentic MN4 #26282D Dark Floating Excerpt Capsule anchored tightly to text selection
                let hasValidSelectedExcerpt = selectedExistingExcerptID.map { id in
                    store.excerpts.contains(where: { $0.id == id })
                } ?? true
                if store.readerToolMode == .selectText,
                   hasValidSelectedExcerpt,
                   !selectedTextSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    FloatingTextExcerptBar(
                        store: store,
                        documentID: document.id,
                        pageIndex: selectedSectionIndex ?? currentSectionIndex,
                        selectedText: selectedTextSnippet,
                        explicitExistingExcerptID: selectedExistingExcerptID,
                        anchorRect: selectionAnchorRect,
                        containerSize: viewportGeo.size,
                        onCreateExcerpt: { colorIdx, asCloze in
                            _ = commitEPUBExcerpt(colorIdx: colorIdx, asCloze: asCloze, initialComment: nil)
                        },
                        onExplicitAddToMindMap: { colorIdx in
                            _ = commitEPUBExcerpt(colorIdx: colorIdx, asCloze: false, initialComment: nil, forceAutoAddNode: true)
                        },
                        onDismiss: {
                            selectedTextSnippet = ""
                            selectedExistingExcerptID = nil
                            selectedSectionIndex = nil
                            selectionAnchorRect = .zero
                            clearSelectionToken = UUID()
                            if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                                ReaderAnnotationSessionController.shared.pendingSelection = nil
                            }
                        },
                        onSaveComment: { colorIdx, commentText in
                            commitEPUBExcerpt(colorIdx: colorIdx, asCloze: false, initialComment: commentText)
                        }
                    )
                }

                // MN4 Floating EPUB Footnote Preview Popover
                if let footnote = activeFootnotePreview {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            MarginMN4Icon(.excerptCommentBubble, size: 13.5, lineWidth: 1.5)
                                .foregroundStyle(palette.accent.color)
                            Text("脚注预览")
                                .font(MarginTokens.Typography.sectionHeader)
                                .foregroundStyle(palette.primaryText.color)
                            Spacer()
                            Button("跳转至原文") {
                                let targetIdx = footnote.targetSectionIndex
                                let anchorText = footnote.targetAnchorText
                                activeFootnotePreview = nil
                                jumpToEPUBSection(targetIdx, anchorText: anchorText)
                            }
                            .buttonStyle(.plain)
                            .font(MarginTokens.Typography.caption.weight(.medium))
                            .foregroundStyle(palette.accent.color)
                            .mn4ReaderPointingHand()

                            Button {
                                activeFootnotePreview = nil
                            } label: {
                                MarginMN4Icon(.closeCross, size: 12, lineWidth: 1.5)
                                    .foregroundStyle(palette.mutedText.color)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .mn4ReaderPointingHand()
                        }
                        ViewThatFits(in: .vertical) {
                            Text(footnote.bodyText)
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.primaryText.color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            ScrollView(.vertical, showsIndicators: true) {
                                Text(footnote.bodyText)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(palette.primaryText.color)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(height: 160)
                        }
                    }
                    .padding(14)
                    .frame(width: min(460, max(260, viewportGeo.size.width - 48)))
                    .background(palette.cardElevatedBackground.color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
                    .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
                    .mn4ReaderArrowCursor()
                    .position(x: viewportGeo.size.width * 0.5, y: max(110, viewportGeo.size.height - 110))
                    .accessibilityIdentifier("reader.epub.footnotePreview")
                }
            }
        }
        .onReceive(ReaderAnnotationSessionController.shared.$marginExpansionsByDocument) { expansions in
            let expansion = expansions[document.id] ?? .none
            guard isMarginExtendEnabled != expansion.isActive else { return }
            selectedTextSnippet = ""
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
            if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
            }
            isMarginExtendEnabled = expansion.isActive
        }
        .onReceive(store.libraryMetadataUpdates) { _ in
            scheduleSourceRevisionCheck()
        }
        .task(id: "\(document.id)|\(document.filePath)|\(document.fileSize)|\(sourceReloadGeneration)") {
            isMounted = true
            scrollTargetUTF16Range = nil
            scrollTargetGeometryAnchor = nil
            pendingGeometryJump = nil
            renderedTextIdentity = nil
            scrollTargetSubstring = ""
            scrollTargetTrigger = UUID()
            selectedTextSnippet = ""
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
            resolvedPulseRect = nil
            activePulseID = nil
            localSectionIndex = isEffectivePrimaryPane ? max(0, store.activePageIndex) : max(0, document.currentPage)
            isMarginExtendEnabled = ReaderAnnotationSessionController.shared.marginExpansion(for: document.id).isActive
            await loadEPUBDocument()
            guard !Task.isCancelled else { return }
            if let jump = store.latestPulseJump,
               jump.documentID == document.id,
               abs(jump.timestamp.timeIntervalSinceNow) < 5.0 {
                applyEPUBPulseJump(jump)
            }
        }
        .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion), value: isLoading)
        .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion), value: showLoadingSpinner)
        .onDisappear {
            isMounted = false
            continuousSyncBox.clearDocument()
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            sourceProbeTask?.cancel()
            sourceProbeTask = nil
            sourceProbeID = nil
            indexingTask?.cancel()
            indexingTask = nil
            positionPersistence.flush()
            MarginLiveTelemetryBridge.shared.clearViewport(forDocumentID: document.id)
        }
        .onReceive(EPUBReaderNavigationCenter.shared.$request) { request in
            if let request { applyNavigationRequest(request) }
        }
        .onChange(of: document.currentPage) { _, newPage in
            if !isEffectivePrimaryPane {
                let target = max(0, newPage)
                if localSectionIndex != target {
                    localSectionIndex = target
                    selectedTextSnippet = ""
                    selectionAnchorRect = .zero
                    clearSelectionToken = UUID()
                    if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                        ReaderAnnotationSessionController.shared.pendingSelection = nil
                    }
                }
            }
        }
        .onChange(of: store.activePageIndex) { _, newPage in
            if isEffectivePrimaryPane {
                let target = max(0, newPage)
                if localSectionIndex != target {
                    localSectionIndex = target
                }
                if let continuousDoc = continuousSyncBox.latestContinuousDoc,
                   store.readerDisplayMode == .continuous {
                    if continuousSyncBox.lastScrollReportedSection == target {
                        continuousSyncBox.lastScrollReportedSection = nil
                    } else if continuousSyncBox.lastAppliedPulseJumpPage == target {
                        continuousSyncBox.lastAppliedPulseJumpPage = nil
                    } else {
                        let globalStart = continuousDoc.globalStartOffset(forSectionIndex: target)
                        scrollTargetSubstring = ""
                        scrollTargetUTF16Range = NSRange(location: globalStart, length: 0)
                        scrollTargetTrigger = UUID()
                    }
                    return
                }
                selectedTextSnippet = ""
                selectionAnchorRect = .zero
                clearSelectionToken = UUID()
                if let pending = ReaderAnnotationSessionController.shared.pendingSelection,
                   pending.documentID == document.id,
                   pending.pageIndex != target {
                    ReaderAnnotationSessionController.shared.pendingSelection = nil
                }
            }
        }
        .onChange(of: store.latestPulseJump) { _, jump in
            guard let jump, jump.documentID == document.id else { return }
            applyEPUBPulseJump(jump)
        }
        .onChange(of: store.readerToolMode) { _, mode in
            if mode != .selectText {
                selectedTextSnippet = ""
                selectedExistingExcerptID = nil
                selectedSectionIndex = nil
                selectionAnchorRect = .zero
                clearSelectionToken = UUID()
            }
        }
        .onChange(of: store.isReaderImmersive) { _, _ in
            selectedTextSnippet = ""
            selectedExistingExcerptID = nil
            selectedSectionIndex = nil
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
        }
        .onChange(of: store.contentMutationRevision) { _, _ in
            if let exID = selectedExistingExcerptID,
               !store.excerpts.contains(where: { $0.id == exID }) {
                selectedTextSnippet = ""
                selectedExistingExcerptID = nil
                selectedSectionIndex = nil
                selectionAnchorRect = .zero
                clearSelectionToken = UUID()
            }
        }
    }

    private func buildContinuousBookDocument(
        book: EPUBBook,
        palette: MarginThemePalette,
        paperBackground: MarginRGBA,
        theme: ThemePreset,
        preserveImageColors: Bool,
        zoomScale: Double,
        typography: EPUBTypographySettings,
        contentWidth: CGFloat,
        coverImageMaxHeight: CGFloat,
        searchQuery: String
    ) -> EPUBContinuousBookDocument {
        let stitched = NSMutableAttributedString()
        var spans: [EPUBContinuousSectionSpan] = []
        spans.reserveCapacity(book.sections.count)

        let sepPara = NSMutableParagraphStyle()
        sepPara.alignment = .center
        sepPara.paragraphSpacingBefore = 26
        sepPara.paragraphSpacing = 22
        let sepAttr = NSAttributedString(
            string: "\n────────────\n",
            attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: palette.divider.withOpacity(0.50).nsColor,
                .paragraphStyle: sepPara
            ]
        )

        for sec in book.sections {
            if sec.index > 0 && stitched.length > 0 {
                stitched.append(sepAttr)
            }
            let startLoc = stitched.length
            let secAttr = buildSectionAttributedString(
                section: sec,
                archive: book.archive,
                excerpts: [],
                palette: palette,
                paperBackground: paperBackground,
                theme: theme,
                preserveImageColors: preserveImageColors,
                zoomScale: zoomScale,
                typography: typography,
                contentWidth: contentWidth,
                imageMaxHeight: sec.isCoverOnly ? coverImageMaxHeight : CGFloat.greatestFiniteMagnitude,
                searchQuery: searchQuery,
                recallMaskEnabled: false
            )
            stitched.append(secAttr)
            spans.append(EPUBContinuousSectionSpan(
                sectionIndex: sec.index,
                globalUTF16Range: NSRange(location: startLoc, length: stitched.length - startLoc)
            ))
        }
        return EPUBContinuousBookDocument(attributedString: stitched, sectionSpans: spans)
    }

    private func publishContinuousReadingLocation(
        _ metrics: EPUBViewportMetrics,
        continuousDoc: EPUBContinuousBookDocument,
        book: EPUBBook
    ) {
        var activeSecIdx = min(
            max(0, continuousDoc.sectionIndex(forGlobalUTF16Offset: metrics.characterOffset)),
            book.sections.count - 1
        )
        let bookFrac = min(1, max(0, metrics.fraction))
        if bookFrac >= 0.998 && !book.sections.isEmpty {
            activeSecIdx = book.sections.count - 1
        }
        let activeSec = book.sections[activeSecIdx]
        let span = continuousDoc.span(forSectionIndex: activeSecIdx)
        let localOffset = max(0, metrics.characterOffset - (span?.globalUTF16Range.location ?? 0))

        let center = EPUBReaderNavigationCenter.shared
        center.publish(EPUBReadingLocation(
            documentID: document.id,
            sectionIndex: activeSecIdx,
            sectionCount: book.sections.count,
            sectionTitle: activeSec.title,
            metrics: EPUBViewportMetrics(
                characterOffset: localOffset,
                characterCount: span?.globalUTF16Range.length ?? metrics.characterCount,
                pageIndex: metrics.pageIndex,
                pageCount: metrics.pageCount,
                fraction: bookFrac,
                scrollOffsetY: metrics.scrollOffsetY,
                scrollableHeight: metrics.scrollableHeight,
                viewportHeight: metrics.viewportHeight,
                visibleTextPreview: metrics.visibleTextPreview
            ),
            precedingWeight: 0,
            sectionWeight: 1,
            totalWeight: 1
        ))

        if isEffectivePrimaryPane {
            MarginLiveTelemetryBridge.shared.updateViewport(LiveViewportTelemetry(
                documentID: document.id, format: "epub",
                pageIndex: activeSecIdx, pageCount: book.sections.count,
                chapterIndex: activeSecIdx, chapterTitle: activeSec.title,
                scrollY: metrics.scrollOffsetY, scrollableHeight: metrics.scrollableHeight,
                viewportHeight: metrics.viewportHeight, scrollFraction: bookFrac,
                visibleTextPreview: metrics.visibleTextPreview,
                isAtCover: activeSecIdx == 0 && bookFrac < 0.005,
                canScrollUp: metrics.scrollOffsetY > 0.5,
                canScrollDown: metrics.scrollableHeight > 0.5 && metrics.scrollOffsetY < metrics.scrollableHeight - 0.5,
                zoomScale: store.readerZoomScale, displayMode: store.readerDisplayMode.rawValue,
                source: "renderer-continuous"
            ))
        }

        if activeSecIdx != currentSectionIndex {
            continuousSyncBox.lastScrollReportedSection = activeSecIdx
            localSectionIndex = activeSecIdx
            if isEffectivePrimaryPane {
                store.updateDocumentProgress(documentID: document.id, pageIndex: activeSecIdx)
            }
        }

        let sectionLocalFrac = min(1.0, max(0.0, Double(localOffset) / Double(max(1, span?.globalUTF16Range.length ?? 1))))
        store.recordReaderViewport(
            documentID: document.id, pageIndex: activeSecIdx,
            anchor: ReaderViewportAnchor(kind: "epub", x: 0, y: sectionLocalFrac, zoom: store.readerZoomScale)
        )
        if let version = loadedSourceVersion {
            let position = EPUBSavedReadingPosition(
                sourceByteCount: version.byteCount, sourceModifiedAt: version.modifiedAt,
                sourceInode: version.inode, sourceDevice: version.device,
                sectionIndex: activeSecIdx, characterOffset: localOffset, fraction: bookFrac
            )
            positionPersistence.save(position, documentID: document.id, database: store.database)
        }
    }

    private func publishReadingLocation(_ metrics: EPUBViewportMetrics, section: EPUBSection, book: EPUBBook) {
        let center = EPUBReaderNavigationCenter.shared
        let metadata = center.sections[document.id] ?? []
        let entry = metadata.indices.contains(section.index) ? metadata[section.index] : nil
        let totalWeight = metadata.last?.totalWeight ?? 0
        center.publish(EPUBReadingLocation(
            documentID: document.id, sectionIndex: section.index, sectionCount: book.sections.count,
            sectionTitle: section.title, metrics: metrics, precedingWeight: entry?.precedingWeight ?? totalWeight,
            sectionWeight: entry?.weight ?? 1, totalWeight: totalWeight
        ))
        if isEffectivePrimaryPane {
            MarginLiveTelemetryBridge.shared.updateViewport(LiveViewportTelemetry(
                documentID: document.id, format: "epub",
                pageIndex: section.index, pageCount: book.sections.count,
                chapterIndex: section.index, chapterTitle: section.title,
                scrollY: metrics.scrollOffsetY, scrollableHeight: metrics.scrollableHeight,
                viewportHeight: metrics.viewportHeight, scrollFraction: metrics.fraction,
                visibleTextPreview: metrics.visibleTextPreview,
                isAtCover: section.index == 0 && metrics.fraction < 0.0001,
                canScrollUp: section.index > 0 || metrics.fraction > 0.0001,
                canScrollDown: section.index + 1 < book.sections.count ||
                    (store.readerDisplayMode == .twoPage
                        ? metrics.pageIndex + 2 < metrics.pageCount
                        : metrics.scrollableHeight > 0.001 && metrics.fraction < 0.9999),
                zoomScale: store.readerZoomScale, displayMode: store.readerDisplayMode.rawValue,
                source: store.readerDisplayMode == .continuous ? "renderer" : "renderer-paged"
            ))
        }
        store.recordReaderViewport(
            documentID: document.id, pageIndex: section.index,
            anchor: ReaderViewportAnchor(kind: "epub", x: 0, y: metrics.fraction, zoom: store.readerZoomScale)
        )
        guard let version = loadedSourceVersion, section.index == currentSectionIndex else { return }
        let position = EPUBSavedReadingPosition(
            sourceByteCount: version.byteCount, sourceModifiedAt: version.modifiedAt,
            sourceInode: version.inode, sourceDevice: version.device,
            sectionIndex: section.index, characterOffset: metrics.characterOffset, fraction: metrics.fraction
        )
        positionPersistence.save(position, documentID: document.id, database: store.database)
    }

    private func applyNavigationRequest(_ request: EPUBNavigationRequest) {
        guard request.documentID == document.id, request.id != handledNavigationRequest,
              let book, !book.sections.isEmpty else { return }
        handledNavigationRequest = request.id
        DispatchQueue.main.async { EPUBReaderNavigationCenter.shared.acknowledge(requestID: request.id) }
        switch request.action {
        case .seek(let sectionIndex, let fraction):
            let target = min(max(0, sectionIndex), book.sections.count - 1)
            localSectionIndex = target
            if let continuousDoc = continuousSyncBox.latestContinuousDoc,
               store.readerDisplayMode == .continuous,
               let span = continuousDoc.span(forSectionIndex: target) {
                continuousSyncBox.lastScrollReportedSection = target
                store.updateDocumentProgress(documentID: document.id, pageIndex: target)
                let clampedFrac = min(1.0, max(0.0, fraction))
                let localOff = Int((Double(span.globalUTF16Range.length) * clampedFrac).rounded())
                let globalOff = min(
                    span.globalUTF16Range.location + max(0, span.globalUTF16Range.length - 1),
                    span.globalUTF16Range.location + localOff
                )
                viewportEndScrollTrigger = nil
                scrollTargetSubstring = ""
                scrollTargetUTF16Range = NSRange(location: globalOff, length: 0)
                scrollTargetTrigger = request.id
            } else {
                store.updateDocumentProgress(documentID: document.id, pageIndex: target)
                viewportEndScrollTrigger = nil
                viewportSeekFraction = fraction
                viewportSeekTrigger = request.id
            }
            selectedTextSnippet = ""
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
        case .step(let direction):
            viewportStepDirection = direction
            viewportStepTrigger = request.id
        }
    }

    @discardableResult
    private func commitEPUBExcerpt(colorIdx: Int, asCloze: Bool, initialComment: String?, forceAutoAddNode: Bool = false) -> Bool {
        let clean = selectedTextSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, store.readerAnnotationStudySetID != nil else { return false }
        var spans: [ClozeSpan] = []
        if asCloze && !store.isDocumentReaderVisible {
            spans.append(ClozeSpan(
                clozeIndex: 1,
                location: 0,
                length: (clean as NSString).length,
                answerText: clean
            ))
        }
        let targetSectionIdx = selectedSectionIndex ?? currentSectionIndex
        let resolvedAutoAdd: Bool? = store.isDocumentReaderVisible ? false : (forceAutoAddNode ? true : nil)
        let (excerpt, _) = store.createExcerpt(
            documentID: document.id,
            pageIndex: targetSectionIdx,
            kind: .text,
            text: clean,
            rects: [],
            colorIndex: colorIdx,
            clozeSpans: spans,
            autoAddNode: resolvedAutoAdd
        )
        guard store.database.getExcerpt(id: excerpt.id) != nil else { return false }
        if let selection = selectedUTF16Range, let version = loadedSourceVersion,
           let anchor = EPUBExcerptTextAnchor.capture(selection: selection, selectedText: selectedTextSnippet,
                                                       sectionIndex: targetSectionIdx, version: version) {
            anchor.save(excerptID: excerpt.id, database: store.database)
        }
        if let comment = initialComment?.trimmingCharacters(in: .whitespacesAndNewlines),
           !comment.isEmpty {
            guard ReaderExcerptCommentPersistence.append(comment, to: excerpt, store: store) else { return false }
        }
        selectedTextSnippet = ""
        selectionAnchorRect = .zero
        clearSelectionToken = UUID()
        return true
    }

    private func receiveRenderedTextIdentity(sectionIndex: Int, utf16Length: Int, digest: String, sourceIdentity: String) {
        guard !isLoading, sectionIndex == currentSectionIndex,
              sourceIdentity == loadedSourceVersion?.cacheIdentity else { return }
        let identity = EPUBRenderedTextIdentity(documentID: document.id, sectionIndex: sectionIndex,
                                               utf16Length: utf16Length, sourceTextDigest: digest)
        if renderedTextIdentity != identity { renderedTextIdentity = identity }
        if let jump = pendingGeometryJump { resolveGeometryJump(jump, identity: identity) }
    }

    private func resolveGeometryJump(_ jump: PulseJumpRequest, identity: EPUBRenderedTextIdentity) {
        guard jump.documentID == identity.documentID, jump.pageIndex == identity.sectionIndex,
              let excerptID = jump.excerptID,
              let geometry = store.excerpts.first(where: { $0.id == excerptID })?.textGeometryAnchor else { return }
        pendingGeometryJump = nil
        guard let range = EPUBGeometryJumpTarget.range(for: geometry, sectionIndex: identity.sectionIndex,
            utf16Length: identity.utf16Length, sourceTextDigest: identity.sourceTextDigest) else {
            activePulseID = nil
            scrollTargetGeometryAnchor = nil
            scrollTargetUTF16Range = nil
            return
        }
        scrollTargetSubstring = ""
        scrollTargetUTF16Range = range
        scrollTargetGeometryAnchor = geometry
        scrollTargetTrigger = jump.id
        activePulseID = jump.id
    }

    private func applyEPUBPulseJump(_ jump: PulseJumpRequest) {
        pendingGeometryJump = nil
        scrollTargetGeometryAnchor = nil
        if !isEffectivePrimaryPane { localSectionIndex = max(0, jump.pageIndex) }

        if store.readerDisplayMode == .continuous, let book, book.sections.count > 1 {
            guard let continuousDoc = continuousSyncBox.latestContinuousDoc else {
                continuousSyncBox.pendingContinuousPulseJump = jump
                return
            }
            let targetPage = min(max(0, jump.pageIndex), book.sections.count - 1)
            continuousSyncBox.lastAppliedPulseJumpPage = targetPage
            let span = continuousDoc.span(forSectionIndex: targetPage)
            let spanRange = span?.globalUTF16Range ?? NSRange(location: 0, length: continuousDoc.attributedString.length)
            let nsStr = continuousDoc.attributedString.string as NSString

            if let anchor = jump.viewportAnchor, anchor.kind == "epub" {
                let localOff = Int((Double(spanRange.length) * min(1, max(0, anchor.y))).rounded())
                scrollTargetSubstring = ""
                scrollTargetUTF16Range = NSRange(location: spanRange.location + localOff, length: 0)
                scrollTargetTrigger = jump.id
                resolvedPulseRect = nil
                activePulseID = nil
                return
            }

            resolvedPulseRect = nil
            activePulseID = jump.id

            if let exID = jump.excerptID, let ex = store.excerpts.first(where: { $0.id == exID }) {
                if !ex.text.isEmpty,
                   let anchor = EPUBExcerptTextAnchor.load(excerptID: exID, database: store.database),
                   anchor.matches(sectionIndex: targetPage, version: loadedSourceVersion),
                   let globalRange = continuousDoc.globalRange(sectionIndex: targetPage, localRange: anchor.range) {
                    scrollTargetSubstring = ""
                    scrollTargetUTF16Range = globalRange
                    scrollTargetTrigger = jump.id
                    return
                }
                if !ex.text.isEmpty {
                    let needle = ex.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let found = nsStr.range(of: needle, options: .caseInsensitive, range: spanRange)
                    if found.location != NSNotFound {
                        scrollTargetSubstring = ""
                        scrollTargetUTF16Range = found
                        scrollTargetTrigger = jump.id
                        return
                    }
                    if needle.count > 36 {
                        let shortFound = nsStr.range(of: String(needle.prefix(36)), options: .caseInsensitive, range: spanRange)
                        if shortFound.location != NSNotFound {
                            scrollTargetSubstring = ""
                            scrollTargetUTF16Range = shortFound
                            scrollTargetTrigger = jump.id
                            return
                        }
                    }
                }
            }

            if let kw = jump.searchKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
                let found = nsStr.range(of: kw, options: .caseInsensitive, range: spanRange)
                if found.location != NSNotFound {
                    scrollTargetSubstring = ""
                    scrollTargetUTF16Range = found
                    scrollTargetTrigger = jump.id
                    return
                }
            }

            // Always land cleanly on the target section's top (never hijack via front-matter TOC!).
            scrollTargetSubstring = ""
            scrollTargetUTF16Range = NSRange(location: spanRange.location, length: 0)
            scrollTargetTrigger = jump.id
            return
        }

        if let anchor = jump.viewportAnchor, anchor.kind == "epub" {
            viewportEndScrollTrigger = nil
            viewportSeekFraction = anchor.y
            viewportSeekTrigger = jump.id
            resolvedPulseRect = nil
            activePulseID = nil
            scrollTargetUTF16Range = nil
            return
        }
        scrollTargetUTF16Range = nil
        resolvedPulseRect = nil
        activePulseID = jump.id
        if let exID = jump.excerptID, let ex = store.excerpts.first(where: { $0.id == exID }) {
            if !ex.text.isEmpty,
               let anchor = EPUBExcerptTextAnchor.load(excerptID: exID, database: store.database),
               anchor.matches(sectionIndex: jump.pageIndex, version: loadedSourceVersion) {
                scrollTargetSubstring = ex.text
                scrollTargetUTF16Range = anchor.range
                scrollTargetTrigger = jump.id
                return
            }
            if ex.textGeometryAnchor != nil {
                activePulseID = nil
                scrollTargetSubstring = ""
                pendingGeometryJump = jump
                if let identity = renderedTextIdentity { resolveGeometryJump(jump, identity: identity) }
                return
            }
            if !ex.text.isEmpty {
                scrollTargetSubstring = ex.text
                scrollTargetTrigger = jump.id
                return
            }
        }
        if let kw = jump.searchKeyword, !kw.isEmpty {
            scrollTargetSubstring = kw
        } else {
            scrollTargetSubstring = ""
        }
        scrollTargetTrigger = jump.id
    }

    private func stepSection(_ delta: Int, total: Int) {
        let next = min(max(0, currentSectionIndex + delta), total - 1)
        if next != currentSectionIndex {
            if isEffectivePrimaryPane {
                store.recordReadingJump(fromDocID: document.id, fromPage: currentSectionIndex)
            }
            selectedTextSnippet = ""
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
            if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
            }
        }
        localSectionIndex = next
        store.updateDocumentProgress(documentID: document.id, pageIndex: next)
    }

    private func jumpToEPUBSection(_ targetIndex: Int, anchorText: String) {
        guard let book, targetIndex >= 0, targetIndex < book.sections.count else { return }
        selectedTextSnippet = ""
        selectionAnchorRect = .zero
        clearSelectionToken = UUID()
        if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
            ReaderAnnotationSessionController.shared.pendingSelection = nil
        }
        viewportEndScrollTrigger = nil
        // Always record reading history (even on same-chapter footnote jumps) so `<` Back returns cleanly.
        if isEffectivePrimaryPane {
            store.recordReadingJump(fromDocID: document.id, fromPage: currentSectionIndex)
        }
        localSectionIndex = targetIndex
        if let continuousDoc = continuousSyncBox.latestContinuousDoc,
           store.readerDisplayMode == .continuous {
            continuousSyncBox.lastScrollReportedSection = targetIndex
            store.updateDocumentProgress(documentID: document.id, pageIndex: targetIndex)
            let globalStart = continuousDoc.globalStartOffset(forSectionIndex: targetIndex)
            if !anchorText.isEmpty,
               let span = continuousDoc.span(forSectionIndex: targetIndex) {
                let nsStr = continuousDoc.attributedString.string as NSString
                let firstLine = anchorText.components(separatedBy: .newlines).first ?? anchorText
                let found = nsStr.range(of: firstLine, options: [], range: span.globalUTF16Range)
                if found.location != NSNotFound {
                    scrollTargetUTF16Range = found
                    scrollTargetSubstring = ""
                    scrollTargetTrigger = UUID()
                    return
                }
            }
            scrollTargetUTF16Range = NSRange(location: globalStart, length: 0)
            scrollTargetSubstring = ""
            scrollTargetTrigger = UUID()
            return
        }
        store.updateDocumentProgress(documentID: document.id, pageIndex: targetIndex)
        scrollTargetUTF16Range = nil
        scrollTargetSubstring = anchorText
        scrollTargetTrigger = UUID()
        if anchorText.isEmpty {
            viewportStartScrollTrigger = UUID()
        }
    }

    private func openEPUBLink(
        _ href: String,
        from fallbackSection: EPUBSection,
        clickedCharIndex: Int = -1,
        continuousDoc: EPUBContinuousBookDocument? = nil
    ) -> Bool {
        let link = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return true }
        // Absolute links keep AppKit's normal URL handling; archive-relative links
        // must stay inside this reader instead of being handed to the workspace.
        if URLComponents(string: link)?.scheme != nil { return false }
        guard let book else { return true }

        // Resolve the actual clicked section from `clickedCharIndex` in continuous mode so
        // clicking Ch 10's `[10]` while viewport top is Ch 9 NEVER opens another chapter's `#note10`!
        let sourceSection: EPUBSection = {
            if let continuousDoc, clickedCharIndex >= 0 {
                let secIdx = continuousDoc.sectionIndex(forGlobalUTF16Offset: clickedCharIndex)
                if secIdx >= 0 && secIdx < book.sections.count {
                    return book.sections[secIdx]
                }
            }
            return fallbackSection
        }()

        let fragment = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let anchorID = fragment.count == 2
            ? (String(fragment[1]).removingPercentEncoding ?? String(fragment[1])) : ""

        let target: EPUBSection?
        if link.hasPrefix("#") {
            if !anchorID.isEmpty, sourceSection.anchorTextByID[anchorID] != nil {
                target = sourceSection
            } else if !anchorID.isEmpty, let matched = book.sections.first(where: { $0.anchorTextByID[anchorID] != nil }) {
                target = matched
            } else {
                target = sourceSection
            }
        } else {
            let path = EPUBArchiveReader.resolveRelativePath(link, relativeTo: sourceSection.archivePath)
            target = book.sections.first(where: { $0.archivePath == path })
                ?? book.sections.first(where: { $0.archivePath.caseInsensitiveCompare(path) == .orderedSame })
        }

        guard let target else {
            store.showToast("无法找到链接指向的 EPUB 章节")
            return true
        }

        let anchorText = target.anchorTextByID[anchorID] ?? ""
        if !anchorID.isEmpty && !anchorText.isEmpty {
            selectedTextSnippet = ""
            selectedExistingExcerptID = nil
            selectedSectionIndex = nil
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
            activeFootnotePreview = EPUBFootnotePreview(
                label: anchorID,
                bodyText: anchorText,
                targetSectionIndex: target.index,
                targetAnchorText: anchorText
            )
            return true
        }

        jumpToEPUBSection(target.index, anchorText: anchorText)
        return true
    }

    @MainActor
    private func scheduleSourceRevisionCheck() {
        guard isMounted, !isLoading else { return }
        sourceProbeTask?.cancel()
        let requestID = UUID()
        sourceProbeID = requestID
        let docID = document.id
        let sourcePath = document.filePath
        let baseline = loadedSourceVersion
        sourceProbeTask = Task { @MainActor in
            defer {
                if sourceProbeID == requestID {
                    sourceProbeTask = nil
                    sourceProbeID = nil
                }
            }
            do { try await Task.sleep(nanoseconds: 80_000_000) } catch { return }
            guard !Task.isCancelled, isMounted, sourceProbeID == requestID else { return }
            let worker = Task.detached(priority: .utility) {
                NativeReaderSourceVersion(revision: ReaderDocumentSourceRevision.read(filePath: sourcePath))
            }
            let currentVersion = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, isMounted, !isLoading, sourceProbeID == requestID,
                  document.id == docID, document.filePath == sourcePath,
                  let current = store.database.getDocument(id: docID), !current.isTrashed,
                  current.filePath == sourcePath, loadedSourceVersion == baseline,
                  currentVersion != baseline else { return }
            sourceReloadGeneration &+= 1
        }
    }

    @MainActor
    private func loadEPUBDocument() async {
        indexingTask?.cancel()
        indexingTask = nil
        loadingSpinnerTask?.cancel()
        showLoadingSpinner = false
        isLoading = true
        loadError = nil
        book = nil
        sourceRevision = UUID()
        loadingSpinnerTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, isLoading else { return }
            showLoadingSpinner = true
        }
        let url = URL(fileURLWithPath: document.filePath)
        let docID = document.id
        let sourcePath = document.filePath
        let db = store.database

        let loader = Task.detached(priority: .userInitiated) {
            let version = NativeReaderSourceVersion(revision: ReaderDocumentSourceRevision.read(filePath: sourcePath))
            guard !Task.isCancelled, version != nil else { return (book: nil as EPUBBook?, version: version) }
            let parsed = NativeEPUBParser.parseBook(at: url)
            guard !Task.isCancelled,
                  NativeReaderSourceVersion(revision: ReaderDocumentSourceRevision.read(filePath: sourcePath)) == version else {
                return (book: nil as EPUBBook?, version: version)
            }
            return (book: parsed, version: version)
        }
        let loaded = await withTaskCancellationHandler {
            await loader.value
        } onCancel: {
            loader.cancel()
        }

        guard !Task.isCancelled, isMounted,
              let currentDocument = db.getDocument(id: docID), !currentDocument.isTrashed,
              currentDocument.filePath == sourcePath else { return }
        let sourceVersion = loaded.version
        loadedSourceVersion = sourceVersion
        guard let parsed = loaded.book, !parsed.sections.isEmpty else {
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            showLoadingSpinner = false
            isLoading = false
            onTOCLoaded?([])
            loadError = "无法解析 EPUB 文件：\(url.lastPathComponent)"
            scheduleSourceRevisionCheck()
            return
        }
        let saved = db.getSetting(forKey: EPUBSavedReadingPosition.storageKey(documentID: docID))
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(EPUBSavedReadingPosition.self, from: $0) }
        savedReadingPosition = saved?.matches(sourceVersion) == true ? saved : nil
        // Reconcile before consuming a queued seek; otherwise old metadata can clamp its target.
        // A failure leaves the navigation request pending and unacknowledged.
        guard store.reconcileReaderPageCount(documentID: docID, pageCount: max(1, parsed.sections.count), expectedFilePath: sourcePath) else {
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            showLoadingSpinner = false
            isLoading = false
            loadError = "EPUB 章节信息已变化，请重新打开文档"
            return
        }
        EPUBReaderNavigationCenter.shared.register(documentID: docID, sections: parsed.sections,
                                                    sourceRevision: sourceVersion?.cacheIdentity)
        book = parsed
        loadingSpinnerTask?.cancel()
        loadingSpinnerTask = nil
        showLoadingSpinner = false
        isLoading = false
        onTOCLoaded?(parsed.toc)
        if let request = EPUBReaderNavigationCenter.shared.request { applyNavigationRequest(request) }
        scheduleSourceRevisionCheck()

        // Read the latest row and patch only derived metadata under one transaction.
        // A background progress commit, rename, trash, or file replacement cannot
        // be overwritten by the document value captured when parsing started.
        let metadataChanged = (try? db.inTransaction { () throws -> Bool in
            guard !Task.isCancelled, var current = db.getDocument(id: docID),
                  !current.isTrashed, current.filePath == sourcePath,
                  NativeReaderSourceVersion(url: url) == sourceVersion else { return false }
            var changed = false
            if current.coverImagePath == nil,
               let coverPath = parsed.coverImagePath,
               let original = parsed.archive.extractImage(at: coverPath, maxPixelDimension: 1024) {
                let scale = min(1, 512 / max(1, max(original.size.width, original.size.height)))
                let size = NSSize(width: original.size.width * scale, height: original.size.height * scale)
                if let image = NativeReaderImageRasterizer.rasterize(original, size: size),
                   let rep = image.representations.first as? NSBitmapImageRep,
                   let png = rep.representation(using: .png, properties: [:]) {
                    let coverURL = db.mediaDirectoryURL.appendingPathComponent("epub_cover_\(docID).png")
                    do {
                        try png.write(to: coverURL, options: .atomic)
                        current.coverImagePath = coverURL.path
                        changed = true
                    } catch {
                        // A cover cache failure must not discard the chapter count repair.
                    }
                }
            }
            if changed { try db.upsertDocument(current) }
            return changed
        }) ?? false
        if metadataChanged { store.reloadAll() }

        let sections = parsed.sections
        indexingTask = Task.detached(priority: .utility) {
            do {
                try db.inTransaction {
                    guard let current = db.getDocument(id: docID),
                          !current.isTrashed, current.filePath == sourcePath,
                          NativeReaderSourceVersion(url: url) == sourceVersion else { return }
                    var pageTexts: [(pageIndex: Int, rawText: String, ocrText: String)] = []
                    pageTexts.reserveCapacity(sections.count)
                    for section in sections {
                        try Task.checkCancellation()
                        pageTexts.append((section.index, "\(section.title)\n\(section.plainText)", ""))
                    }
                    try db.replaceDocumentPageTexts(documentID: docID, pageTexts: pageTexts)
                    try Task.checkCancellation()
                    guard NativeReaderSourceVersion(url: url) == sourceVersion else {
                        throw CancellationError()
                    }
                }
            } catch {
                // Cancellation rolls back this batch; reopening repairs any missing index.
            }
        }
    }

    static func paragraphContainsMixedCJKAndLatin(_ runs: [EPUBInlineRun]) -> Bool {
        var hasCJK = false
        var hasLatinWord = false
        var consecutiveLatin = 0

        for run in runs {
            for scalar in run.text.unicodeScalars {
                let v = scalar.value
                let isASCIIAlpha = (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                if isASCIIAlpha {
                    consecutiveLatin += 1
                    if consecutiveLatin >= 2 {
                        hasLatinWord = true
                    }
                } else {
                    consecutiveLatin = 0
                    if (v >= 0x4E00 && v <= 0x9FFF)      // CJK Unified Ideographs
                        || (v >= 0x3400 && v <= 0x4DBF)  // CJK Extension A
                        || (v >= 0xF900 && v <= 0xFAFF)  // CJK Compatibility Ideographs
                        || (v >= 0x20000 && v <= 0x3134F) // CJK Extensions B–G
                        || (v >= 0x3040 && v <= 0x309F)  // Hiragana
                        || (v >= 0x30A0 && v <= 0x30FF)  // Katakana
                        || (v >= 0xAC00 && v <= 0xD7AF)  // Hangul Syllables
                        || (v >= 0x1100 && v <= 0x11FF)  // Hangul Jamo
                    {
                        hasCJK = true
                    }
                }
                if hasCJK && hasLatinWord {
                    return true
                }
            }
            consecutiveLatin = 0
        }
        return false
    }

    private struct InlineFontKey: Hashable {
        let base: NSFont
        let size: CGFloat
        let bold: Bool
        let italic: Bool
        let code: Bool
    }

    func buildSectionAttributedString(
        section: EPUBSection,
        archive: EPUBArchiveReader,
        excerpts: [Excerpt],
        palette: MarginThemePalette,
        paperBackground: MarginRGBA,
        theme: ThemePreset,
        preserveImageColors: Bool,
        zoomScale: Double,
        typography: EPUBTypographySettings,
        contentWidth: CGFloat,
        imageMaxHeight: CGFloat,
        searchQuery: String,
        recallMaskEnabled: Bool,
        anchoredRanges: [String: NSRange] = [:]
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseSize = typography.fontSize * CGFloat(max(0.25, min(5, zoomScale)))
        let textColor = MarginTokens.readerPaperInk(for: theme).nsColor
        let secondaryColor = palette.secondaryText.nsColor
        let accentColor = palette.accent.nsColor
        let codeBg = palette.subtleSurface.withOpacity(palette.isDark ? 0.94 : 0.88).nsColor
        let quoteBg = palette.subtleSurface.withOpacity(palette.isDark ? 0.52 : 0.58).nsColor
        var inlineFonts: [InlineFontKey: NSFont] = [:]
        lazy var bodyFont = typography.font(size: baseSize)
        func paragraphStyle(justified: Bool) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = typography.lineHeight
            style.paragraphSpacing = baseSize * typography.paragraphSpacing
            style.alignment = justified ? .justified : .natural
            style.hyphenationFactor = justified ? 0.6 : 0
            return style.copy() as? NSParagraphStyle ?? style
        }
        lazy var naturalStyle = paragraphStyle(justified: false)
        lazy var justifiedStyle = paragraphStyle(justified: true)

        for block in section.blocks {
            switch block.kind {
            case .heading(let level):
                let scaleFactor: CGFloat = switch level {
                case 1: 1.64
                case 2: 1.38
                case 3: 1.20
                default: 1.08
                }
                let headingWeight: NSFont.Weight = level <= 2 ? .bold : .semibold
                let headingInk: NSColor = level <= 4 ? textColor : secondaryColor
                let para = NSMutableParagraphStyle()
                // Official epub-format.css centers headings with 1.5em line height;
                // epub-style.css uses a serif heading face independently of body font.
                para.paragraphSpacingBefore = 0
                para.paragraphSpacing = baseSize * (level == 1 ? 0.50 : 0.42)
                para.lineHeightMultiple = 1.5
                para.alignment = .center
                let font = NSFont(name: level <= 2 ? "Times New Roman Bold" : "Times New Roman", size: baseSize * scaleFactor)
                    ?? typography.font(size: baseSize * scaleFactor, weight: headingWeight)
                appendRuns(block.runs, into: result, baseFont: font, defaultColor: headingInk, accentColor: accentColor, codeBg: codeBg, paragraphStyle: para, fonts: &inlineFonts)
                result.append(NSAttributedString(string: "\n"))

            case .paragraph:
                let justify = typography.justified && !Self.paragraphContainsMixedCJKAndLatin(block.runs)
                appendRuns(block.runs, into: result, baseFont: bodyFont, defaultColor: textColor, accentColor: accentColor, codeBg: codeBg, paragraphStyle: justify ? justifiedStyle : naturalStyle, fonts: &inlineFonts)
                result.append(NSAttributedString(string: "\n"))

            case .table(let rows, let headerRowCount):
                let colCount = max(1, rows.map(\.count).max() ?? 1)
                let table = NSTextTable()
                table.numberOfColumns = colCount
                table.collapsesBorders = true
                table.hidesEmptyCells = false
                table.layoutAlgorithm = .automaticLayoutAlgorithm
                let borderColor = palette.divider.withOpacity(palette.isDark ? 0.65 : 0.72).nsColor
                let headerBg = palette.subtleSurface.withOpacity(palette.isDark ? 0.90 : 0.85).nsColor
                let zebraBg = palette.subtleSurface.withOpacity(palette.isDark ? 0.35 : 0.32).nsColor

                for (rIdx, row) in rows.enumerated() {
                    let isHeader = rIdx < max(1, headerRowCount)
                    for cIdx in 0..<colCount {
                        let cellText = cIdx < row.count ? row[cIdx] : ""
                        let block = NSTextTableBlock(
                            table: table,
                            startingRow: rIdx,
                            rowSpan: 1,
                            startingColumn: cIdx,
                            columnSpan: 1
                        )
                        block.setWidth(0.5, type: .absoluteValueType, for: .border)
                        block.setBorderColor(borderColor)
                        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
                        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)
                        block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
                        block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .maxY)
                        if isHeader {
                            block.backgroundColor = headerBg
                        } else if rIdx % 2 == 1 {
                            block.backgroundColor = zebraBg
                        }
                        let cellPara = NSMutableParagraphStyle()
                        cellPara.textBlocks = [block]
                        cellPara.lineHeightMultiple = 1.25
                        let cellFont = typography.font(size: max(11.5, baseSize * 0.92), weight: isHeader ? .semibold : .regular)
                        result.append(NSAttributedString(
                            string: cellText + "\n",
                            attributes: [
                                .font: cellFont,
                                .foregroundColor: textColor,
                                .paragraphStyle: cellPara
                            ]
                        ))
                    }
                }
                let spacerPara = NSMutableParagraphStyle()
                spacerPara.paragraphSpacing = baseSize * 0.45
                result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: spacerPara]))

            case .blockquote:
                let para = NSMutableParagraphStyle()
                para.headIndent = 24
                para.firstLineHeadIndent = 24
                para.tailIndent = -14
                para.lineHeightMultiple = typography.lineHeight
                para.paragraphSpacingBefore = 10
                para.paragraphSpacing = baseSize * typography.paragraphSpacing + 8
                let font = typography.font(size: baseSize * 0.95)
                let quoteStart = result.length
                appendRuns(block.runs, into: result, baseFont: font, defaultColor: secondaryColor, accentColor: accentColor, codeBg: codeBg, paragraphStyle: para, fonts: &inlineFonts)
                result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: para]))
                if result.length > quoteStart {
                    result.addAttribute(
                        MarginReaderSelectableTextView.blockquoteStyleKey,
                        value: MarginReaderBlockquoteStyle(
                            fillColor: quoteBg,
                            accentColor: accentColor.withAlphaComponent(0.78)
                        ),
                        range: NSRange(location: quoteStart, length: result.length - quoteStart)
                    )
                }

            case .codeBlock:
                let para = NSMutableParagraphStyle()
                para.headIndent = 16
                para.firstLineHeadIndent = 16
                para.tailIndent = -12
                para.lineSpacing = 4.0
                para.paragraphSpacingBefore = 6
                para.paragraphSpacing = baseSize * 0.64
                let mono = NSFont.monospacedSystemFont(ofSize: baseSize * 0.88, weight: .regular)
                let str = NSAttributedString(string: block.plainText + "\n", attributes: [
                    .font: mono,
                    .foregroundColor: textColor,
                    .backgroundColor: codeBg,
                    .paragraphStyle: para
                ])
                result.append(str)

            case .listItem(let ordered, let index, let depth):
                let indent = CGFloat(depth + 1) * 20.0
                let para = NSMutableParagraphStyle()
                para.headIndent = indent + 18
                para.firstLineHeadIndent = block.isListContinuation ? indent + 18 : indent
                para.lineHeightMultiple = typography.lineHeight
                para.paragraphSpacing = baseSize * min(typography.paragraphSpacing, 0.6)
                let marker = block.isListContinuation ? "" : (ordered ? "\(index). " : "•  ")
                result.append(NSAttributedString(string: marker, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: .semibold),
                    .foregroundColor: accentColor,
                    .paragraphStyle: para
                ]))
                appendRuns(block.runs, into: result, baseFont: bodyFont, defaultColor: textColor, accentColor: accentColor, codeBg: codeBg, paragraphStyle: para, fonts: &inlineFonts)
                result.append(NSAttributedString(string: "\n"))

            case .image(let archivePath, let alt):
                let maxW = max(72, contentWidth * 0.9)
                if let nsImg = archive.extractImage(at: archivePath, fitting: CGSize(width: maxW, height: imageMaxHeight)) {
                    let scaledSize = nsImg.size
                    if scaledSize.width > 4 && scaledSize.height > 4 {
                        // Render once into the explicitly bounded bitmap before any theme inspection.
                        // Never ask NSImage.cgImage(nil,nil) to snapshot a tall logical image at screen density.
                        guard let resized = NativeReaderImageRasterizer.rasterize(nsImg, size: scaledSize),
                              let bitmap = resized.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
                              let raster = bitmap.cgImage else { continue }
                        let shouldFilterAttachment = theme != .lightWhite
                            && ((MarginTokens.palette(for: theme).isDark && !preserveImageColors)
                                || PDFThemeFilterPipeline.hasLightPaperBackground(raster))
                        let finalRaster = shouldFilterAttachment
                            ? PDFThemeFilterPipeline.filteredCGImage(raster, for: theme, preserveImageColors: preserveImageColors)
                            : raster
                        let attachment = NSTextAttachment()
                        attachment.image = EPUBImageDecoder.bitmapImage(finalRaster, logicalSize: scaledSize)
                        let para = NSMutableParagraphStyle()
                        para.alignment = .center
                        para.paragraphSpacingBefore = 8
                        para.paragraphSpacing = 10
                        let imgAttr = NSMutableAttributedString(attachment: attachment)
                        imgAttr.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: imgAttr.length))
                        result.append(imgAttr)
                        result.append(NSAttributedString(string: "\n"))
                    }
                } else if !alt.isEmpty {
                    result.append(NSAttributedString(string: "[插图：\(alt)]\n", attributes: [
                        .font: NSFont.systemFont(ofSize: baseSize * 0.88),
                        .foregroundColor: secondaryColor
                    ]))
                }

            case .horizontalRule:
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                para.paragraphSpacing = 12
                result.append(NSAttributedString(string: "────────────\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: palette.divider.nsColor,
                    .paragraphStyle: para
                ]))
            }
        }

        // Preserve source characters; all reading/search/recall treatments modify attributes only.
        let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !excerpts.isEmpty || !trimmedSearch.isEmpty else { return result }
        let fullNS = result.mutableString
        var recallRanges: [(range: NSRange, color: NSColor)] = []
        for ex in excerpts where !ex.text.isEmpty {
            let suppliedRange = anchoredRanges[ex.id].flatMap { range -> NSRange? in
                guard range.location >= 0, range.length > 0, range.location <= fullNS.length,
                      range.length <= fullNS.length - range.location, fullNS.substring(with: range) == ex.text else { return nil }
                return range
            }
            let anchoredRange = suppliedRange ?? EPUBExcerptTextAnchor.load(excerptID: ex.id, database: store.database)?
                .verifiedRange(in: fullNS, excerptText: ex.text, sectionIndex: section.index, version: loadedSourceVersion)
            var searchRange = NSRange(location: 0, length: fullNS.length)
            let swatch = MarginTokens.swatch(ex.colorIndex)
            while searchRange.location < fullNS.length {
                let range = anchoredRange ?? fullNS.range(of: ex.text, options: [], range: searchRange)
                if range.location == NSNotFound || range.length == 0 { break }
                result.addAttributes([
                    .backgroundColor: MarginTokens.readerHighlightFill(
                        colorIndex: ex.colorIndex,
                        theme: store.theme,
                        selected: false
                    ).nsColor,
                    NSAttributedString.Key.aexusExcerptID: ex.id
                ], range: range)
                if recallMaskEnabled { recallRanges.append((range, swatch.cardHeader.nsColor)) }
                if anchoredRange != nil { break }
                let nextLoc = range.location + max(1, range.length)
                searchRange = NSRange(location: nextLoc, length: fullNS.length - nextLoc)
            }
        }

        // Apply live in-document search highlights using MN4 swatch 0 / 8 tokens (zero system color leak)
        if !trimmedSearch.isEmpty {
            var searchRange = NSRange(location: 0, length: fullNS.length)
            let highlightBg = MarginTokens.swatch(4).base.withOpacity(palette.isDark ? 0.42 : 0.52).nsColor
            let underlineTint = MarginTokens.swatch(8).cardHeader.nsColor
            while searchRange.location < fullNS.length {
                let found = fullNS.range(of: trimmedSearch, options: .caseInsensitive, range: searchRange)
                if found.location == NSNotFound { break }
                result.addAttributes([
                    .backgroundColor: highlightBg,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: underlineTint
                ], range: found)
                let nextLoc = found.location + max(1, found.length)
                searchRange = NSRange(location: nextLoc, length: fullNS.length - nextLoc)
            }
        }

        // Recall is the final visual pass: search and AppKit link decorations must not reveal answers.
        for mask in recallRanges {
            result.removeAttribute(.link, range: mask.range)
            result.removeAttribute(.underlineColor, range: mask.range)
            result.removeAttribute(.strikethroughColor, range: mask.range)
            result.addAttributes([
                .foregroundColor: mask.color, .backgroundColor: mask.color,
                .underlineStyle: 0, .strikethroughStyle: 0
            ], range: mask.range)
        }
        _ = paperBackground
        return result
    }

    private func appendRuns(
        _ runs: [EPUBInlineRun],
        into target: NSMutableAttributedString,
        baseFont: NSFont,
        defaultColor: NSColor,
        accentColor: NSColor,
        codeBg: NSColor,
        paragraphStyle: NSParagraphStyle,
        fonts: inout [InlineFontKey: NSFont]
    ) {
        for run in runs {
            let scaledSize = baseFont.pointSize * CGFloat(min(3, max(0.5, run.fontScale)))
            let key = InlineFontKey(base: baseFont, size: scaledSize, bold: run.isBold, italic: run.isItalic, code: run.isCode)
            let font: NSFont
            if let cached = fonts[key] {
                font = cached
            } else {
                if run.isCode {
                    font = NSFont.monospacedSystemFont(ofSize: scaledSize * 0.90, weight: run.isBold ? .semibold : .regular)
                } else {
                    let scaled = NSFontManager.shared.convert(baseFont, toSize: scaledSize)
                    var traits: NSFontTraitMask = []
                    if run.isBold { traits.insert(.boldFontMask) }
                    if run.isItalic { traits.insert(.italicFontMask) }
                    font = traits.isEmpty ? scaled : NSFontManager.shared.convert(scaled, toHaveTrait: traits)
                }
                fonts[key] = font
            }

            let fgColor: NSColor = if run.linkHref != nil || run.isCode {
                accentColor
            } else {
                defaultColor
            }

            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: fgColor,
                .paragraphStyle: paragraphStyle
            ]
            if run.isCode {
                attrs[.backgroundColor] = codeBg
            }
            if run.isUnderline {
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if run.isStrikethrough { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.baselineShift != 0 { attrs[.baselineOffset] = baseFont.pointSize * CGFloat(run.baselineShift) }
            if let href = run.linkHref, !href.isEmpty {
                attrs[.link] = href
            }
            target.append(NSAttributedString(string: run.text, attributes: attrs))
        }
    }
}

