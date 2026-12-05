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

// MARK: - MN4 Page Margin Expansion (`Extend` / 页边留白) Card Gutter (Shared by EPUB, Markdown & Image Readers)

struct ReaderMarginExtendGutterView: View {
    @ObservedObject var store: MarginWorkspaceStore
    let documentID: String
    let pageIndex: Int
    let paperColor: Color
    let excerpts: [Excerpt]
    let sectionLabel: String

    @State private var quickMarginNoteDraft: String = ""
    @State private var isAddingMarginNote: Bool = false
    @State private var editingExcerpt: Excerpt? = nil
    @State private var editingCommentDraft: String = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = store.palette

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.extendMargin, size: 13.5, lineWidth: 1.50)
                    .foregroundStyle(palette.secondaryText.color)
                Text("页边留白")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.secondaryText.color)
                if !excerpts.isEmpty {
                    Text("\(excerpts.count)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.accent.color)
                }
                Spacer(minLength: MarginTokens.Spacing.xxs)
                Button {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        isAddingMarginNote.toggle()
                    }
                } label: {
                    MarginMN4Icon(.plus, size: 13.0, lineWidth: 1.50)
                        .foregroundStyle(palette.accent.color)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .strokeBorder(palette.accent.withOpacity(palette.isDark ? 0.32 : 0.22).color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                }
                .buttonStyle(.plain)
                .help(store.isDocumentReaderVisible ? "在当前文档添加页边批注" : "在留白区新建批注卡片")
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: MarginTokens.docTabBarHeight)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
            }

            if isAddingMarginNote {
                VStack(alignment: .trailing, spacing: MarginTokens.Spacing.xs) {
                    TextField(
                        "",
                        text: $quickMarginNoteDraft,
                        prompt: Text(store.isDocumentReaderVisible ? "输入页边批注…" : "输入留白批注（自动入脑图）…").foregroundStyle(palette.mutedText.color)
                    )
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(MarginTokens.Spacing.sm)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                                .fill(palette.cardBackground.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                        .onSubmit {
                            commitQuickMarginCard()
                        }

                    HStack(spacing: MarginTokens.Spacing.xs) {
                        Button("取消") {
                            quickMarginNoteDraft = ""
                            isAddingMarginNote = false
                        }
                        .buttonStyle(.plain)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)

                        Button(store.isDocumentReaderVisible ? "保存" : "制卡") {
                            commitQuickMarginCard()
                        }
                        .buttonStyle(.plain)
                        .disabled(quickMarginNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .font(MarginTokens.Typography.toolbarItem(selected: true))
                        .foregroundStyle(palette.accent.color)
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.md)
                .padding(.bottom, MarginTokens.Spacing.sm)
            }

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                    if excerpts.isEmpty && !isAddingMarginNote {
                        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                            Text(store.isDocumentReaderVisible ? "文档批注" : "留白即卡片")
                                .font(MarginTokens.Typography.sectionHeader)
                                .foregroundStyle(palette.secondaryText.color)
                            Text(store.isDocumentReaderVisible
                                 ? "划词高亮或点击右上角 +，将批注保存在当前文档。"
                                 : "划词摘录或点击右上角 +，即可在 \(sectionLabel) 旁生成双向联动的留白卡片。")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(MarginTokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    }

                    ForEach(excerpts) { ex in
                        marginCardItem(for: ex, palette: palette)
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.md)
                .padding(.vertical, MarginTokens.Spacing.xs)
            }
        }
        .background(
            ZStack {
                paperColor
                palette.subtleSurface.withOpacity(palette.isDark ? 0.38 : 0.34).color
            }
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(width: MarginTokens.Stroke.hairline)
        }
        .popover(item: $editingExcerpt) { excerpt in
            documentCommentEditor(for: excerpt)
        }
    }

    private func documentCommentEditor(for excerpt: Excerpt) -> some View {
        let palette = store.palette
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            Text("编辑文档批注")
                .font(MarginTokens.Typography.sectionHeader)
                .foregroundStyle(palette.primaryText.color)

            TextEditor(text: $editingCommentDraft)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .scrollContentBackground(.hidden)
                .padding(MarginTokens.Spacing.xs)
                .frame(minHeight: 120, maxHeight: 180)
                .background(palette.subtleSurface.color)
                .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control)
                        .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                }
                .accessibilityLabel("文档批注内容")

            HStack {
                Spacer(minLength: 0)
                Button("取消") { editingExcerpt = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard store.updateExcerptComment(excerptID: excerpt.id, comment: editingCommentDraft) else { return }
                    editingExcerpt = nil
                }
                .keyboardShortcut(.defaultAction)
            }
            .foregroundStyle(palette.primaryText.color)
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(width: 320)
        .background(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func commitQuickMarginCard() {
        let trimmed = quickMarginNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, store.readerAnnotationStudySetID != nil else { return }
        let (excerpt, _) = store.createExcerpt(
            documentID: documentID,
            pageIndex: pageIndex,
            kind: .text,
            text: trimmed,
            colorIndex: store.activeColorIndex,
            autoAddNode: store.isDocumentReaderVisible ? false : nil
        )
        guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
        quickMarginNoteDraft = ""
        isAddingMarginNote = false
    }

    private func marginCardItem(for ex: Excerpt, palette: MarginThemePalette) -> some View {
        let swatch = MarginTokens.swatch(ex.colorIndex)
        let linkedNode = store.isDocumentReaderVisible ? nil : ex.linkedNodeID.flatMap { nid in store.nodes.first(where: { $0.id == nid }) }
        let displayTitle = linkedNode?.title ?? ""
        let bodySnippet = ex.ocrText ?? ex.text
        let storedComment = ex.commentText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notePreview = storedComment.isEmpty ? (linkedNode?.comments.first?.content ?? "") : storedComment
        let paperInk = MarginTokens.readerPaperInk(for: store.theme).color

        return Button {
            if store.isDocumentReaderVisible {
                store.jumpToPDFSource(ofExcerpt: ex)
            } else if store.studyLinkMode.linksDocumentToMap, let node = linkedNode {
                _ = store.focusLinkedMindMapNodeGently(node.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if !displayTitle.isEmpty {
                    HStack(spacing: MarginTokens.Spacing.xxs) {
                        Text(displayTitle)
                            .font(MarginTokens.Typography.sectionHeader)
                            .foregroundStyle(palette.primaryText.color)
                            .lineLimit(1)
                        Spacer(minLength: MarginTokens.Spacing.xxs)
                        if linkedNode != nil {
                            MarginMN4Icon(.excerptJumpSource, size: 13.0, lineWidth: 1.50)
                                .foregroundStyle(palette.secondaryText.color)
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .padding(.vertical, 5)
                    .background(swatch.headerFill(isDark: palette.isDark).color)
                }

                if !bodySnippet.isEmpty && bodySnippet != displayTitle {
                    Text(bodySnippet)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(paperInk)
                        .lineSpacing(2)
                        .lineLimit(3)
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .padding(.vertical, MarginTokens.Spacing.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.cardElevatedBackground.color)
                }

                if !notePreview.isEmpty {
                    Rectangle()
                        .fill(palette.dashedSeparator.color)
                        .frame(height: MarginTokens.Stroke.hairline)
                    Text(notePreview)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .lineLimit(2)
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.cardElevatedBackground.color)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                    .strokeBorder(swatch.borderStroke(isDark: palette.isDark).color, lineWidth: MarginTokens.Stroke.subtle)
            )
            .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if store.isDocumentReaderVisible {
                Button("编辑批注") {
                    editingCommentDraft = store.database.getExcerpt(id: ex.id)?.commentText ?? ""
                    editingExcerpt = ex
                }
            }
        }
        .disabled(!store.isDocumentReaderVisible && linkedNode == nil)
        .help(store.isDocumentReaderVisible ? "定位到文档摘录" : (linkedNode != nil ? "点击定位到脑图卡片" : "页边摘录"))
    }
}

public extension NSAttributedString.Key {
    static let aexusExcerptID = NSAttributedString.Key("AexusMarginExcerptID")
}

private final class MarginReaderBlockquoteStyle: NSObject {
    let fillColor: NSColor
    let accentColor: NSColor

    init(fillColor: NSColor, accentColor: NSColor) {
        self.fillColor = fillColor
        self.accentColor = accentColor
    }
}

// MARK: - Shared Selectable High-DPI AppKit NSTextView Sheet (Used by EPUB & Markdown Readers)

public final class MarginReaderSelectableTextView: NSTextView {
    public var readerDocumentID: String = ""
    public var readerSourceIdentity: String = ""
    public var readerPageIndex: Int = 0
    public var readerToolMode: ReaderToolMode = .selectText
    public var onCommitExcerptClearSelection: (() -> Void)?
    public var onClickedExistingExcerptID: ((String) -> Void)?
    public var onResolveSelectionSectionAndRange: ((NSRange) -> (sectionIndex: Int, localRange: NSRange, sourceVersion: NativeReaderSourceVersion?))?
    public var paperSheetColor: NSColor = MarginTokens.readerPaperBackground(for: .lightWhite).nsColor
    public var sheetBackdropColor: NSColor = MarginTokens.palette(for: .lightWhite).readerBackdrop.nsColor
    public var paperBorderColor: NSColor = MarginTokens.palette(for: .lightWhite).divider.nsColor
    public var baseHorizontalPadding: CGFloat = 52
    public var baseVerticalPadding: CGFloat = 40
    public var preferredMaxPaperWidth: CGFloat = 820
    public var isSmartCropped: Bool = false
    public var readerBrightness: CGFloat = 1 {
        didSet { if oldValue != readerBrightness { needsDisplay = true } }
    }
    private var handPanStartScreenPoint: CGPoint?

    public override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        var types = super.writablePasteboardTypes
        let excerptType = NSPasteboard.PasteboardType("app.aexus.marginreader.excerpt-id")
        if !types.contains(excerptType) {
            types.insert(excerptType, at: 0)
        }
        return types
    }

    public override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let excerptType = NSPasteboard.PasteboardType("app.aexus.marginreader.excerpt-id")
        let range = selectedRange()
        if range.length > 0, let storage = textStorage, range.location < storage.length {
            var foundExcerptID: String?
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            storage.enumerateAttribute(.aexusExcerptID, in: clamped, options: []) { value, _, stop in
                if let id = value as? String, !id.isEmpty {
                    foundExcerptID = id
                    stop.pointee = true
                }
            }
            if let foundExcerptID, types.contains(excerptType) {
                pboard.declareTypes([excerptType, .string], owner: nil)
                pboard.setString(foundExcerptID, forType: excerptType)
                pboard.setString((storage.string as NSString).substring(with: clamped), forType: .string)
                return true
            }
        }
        return super.writeSelection(to: pboard, types: types)
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncBookPageInsets()
    }

    public func resolvedPaperSheetRect(for boundsWidth: CGFloat, height: CGFloat) -> CGRect {
        guard !isSmartCropped, boundsWidth > 420 else {
            return CGRect(x: 0, y: 0, width: max(1, boundsWidth), height: max(1, height))
        }
        let sideBackdropMinimum: CGFloat = boundsWidth >= 640 ? 18 : 10
        let availableWidth = max(360, boundsWidth - sideBackdropMinimum * 2)
        let sheetWidth = min(availableWidth, max(500, preferredMaxPaperWidth))
        let originX = floor((boundsWidth - sheetWidth) * 0.5)
        return CGRect(x: max(0, originX), y: 0, width: sheetWidth, height: max(1, height))
    }

    public func syncBookPageInsets() {
        let w = bounds.width > 10 ? bounds.width : (enclosingScrollView?.contentView.bounds.width ?? 680)
        let sheetRect = resolvedPaperSheetRect(for: w, height: max(1, bounds.height))
        let targetWidthInset = max(18, sheetRect.minX + baseHorizontalPadding)
        let targetInset = NSSize(width: targetWidthInset, height: baseVerticalPadding)
        if abs(textContainerInset.width - targetInset.width) > 0.5 || abs(textContainerInset.height - targetInset.height) > 0.5 {
            textContainerInset = targetInset
            needsDisplay = true
        }
    }

    public override func drawBackground(in rect: NSRect) {
        sheetBackdropColor.setFill()
        rect.fill()

        let visibleHeight = max(bounds.height, enclosingScrollView?.contentView.bounds.height ?? bounds.height)
        let sheetRect = resolvedPaperSheetRect(for: bounds.width, height: visibleHeight)

        // Subtle physical paper sheet elevation over the reader backdrop (all 5 themes including Dark Mode).
        if sheetRect.minX >= 1.0, let ctx = NSGraphicsContext.current?.cgContext {
            let isDarkPaper = (paperSheetColor.usingColorSpace(.sRGB)?.brightnessComponent ?? 1.0) < 0.5
            let spec = MarginTokens.Elevation.readerPaper(isDark: isDarkPaper)
            let shadowBand = CGRect(
                x: sheetRect.minX,
                y: rect.minY - spec.radius * 2,
                width: sheetRect.width,
                height: rect.height + spec.radius * 4
            )
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.setShadow(
                offset: CGSize(width: spec.x, height: 0),
                blur: spec.radius,
                color: spec.color.cgColor
            )
            ctx.setFillColor(paperSheetColor.cgColor)
            ctx.fill(shadowBand)
            ctx.restoreGState()
        } else {
            let fillRect = sheetRect.intersection(rect)
            if !fillRect.isNull && !fillRect.isEmpty {
                paperSheetColor.setFill()
                fillRect.fill()
            }
        }

        if sheetRect.minX >= 1.0 {
            paperBorderColor.setFill()
            let leftEdge = CGRect(x: sheetRect.minX, y: rect.minY, width: MarginTokens.Stroke.hairline, height: rect.height)
            if leftEdge.intersects(rect) {
                leftEdge.intersection(rect).fill()
            }
            let rightEdge = CGRect(x: sheetRect.maxX - MarginTokens.Stroke.hairline, y: rect.minY, width: MarginTokens.Stroke.hairline, height: rect.height)
            if rightEdge.intersects(rect) {
                rightEdge.intersection(rect).fill()
            }
        }

        drawBlockquoteBoxes(in: rect)
    }

    static let blockquoteStyleKey = NSAttributedString.Key("com.aexus.margin.epub.blockquoteStyle")

    private func drawBlockquoteBoxes(in dirtyRect: NSRect) {
        guard let storage = textStorage,
              let layoutManager = layoutManager,
              let container = textContainer,
              storage.length > 0 else { return }
        let origin = textContainerOrigin
        let containerRect = NSRect(
            x: dirtyRect.minX - origin.x,
            y: dirtyRect.minY - origin.y,
            width: dirtyRect.width,
            height: dirtyRect.height
        )
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: container)
        guard visibleGlyphRange.length > 0 else { return }
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)
        let columnWidth = container.size.width > 10 ? container.size.width : max(120, bounds.width - textContainerInset.width * 2)
        let boxMinX = origin.x + 8
        let boxWidth = max(40, columnWidth - 16)
        let accentWidth: CGFloat = 3
        let verticalPad: CGFloat = 7
        let cornerRadius = MarginTokens.Radius.control

        storage.enumerateAttribute(Self.blockquoteStyleKey, in: visibleCharRange, options: []) { value, range, _ in
            guard let style = value as? MarginReaderBlockquoteStyle, range.length > 0 else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return }
            var minY = CGFloat.greatestFiniteMagnitude
            var maxY: CGFloat = -CGFloat.greatestFiniteMagnitude
            layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
                minY = min(minY, usedRect.minY)
                maxY = max(maxY, usedRect.maxY)
            }
            guard minY < maxY else { return }
            let boxRect = CGRect(
                x: boxMinX,
                y: origin.y + minY - verticalPad,
                width: boxWidth,
                height: (maxY - minY) + verticalPad * 2
            )
            guard boxRect.intersects(dirtyRect) else { return }

            let cardPath = NSBezierPath(roundedRect: boxRect, xRadius: cornerRadius, yRadius: cornerRadius)
            style.fillColor.setFill()
            cardPath.fill()

            let barRect = CGRect(
                x: boxRect.minX,
                y: boxRect.minY,
                width: accentWidth,
                height: boxRect.height
            )
            let barPath = NSBezierPath(roundedRect: barRect, xRadius: accentWidth * 0.5, yRadius: accentWidth * 0.5)
            style.accentColor.setFill()
            barPath.fill()
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let brightness = readerBrightness.isFinite ? min(1, max(0.25, readerBrightness)) : 1
        guard brightness < 1 else { return }
        let paperRect = resolvedPaperSheetRect(for: bounds.width, height: bounds.height)
        let dimmedRect = paperRect.intersection(dirtyRect)
        guard !dimmedRect.isNull, !dimmedRect.isEmpty else { return }
        NSColor.black.withAlphaComponent(1 - brightness).setFill()
        dimmedRect.fill(using: .sourceOver)
    }

    public override func keyDown(with event: NSEvent) {
        if let readerScroll = enclosingScrollView as? MarginReaderScrollView,
           readerScroll.handleViewportPagingKey(event, hasTextSelection: selectedRange().length > 0) {
            return
        }
        super.keyDown(with: event)
    }

    public override func cursorUpdate(with event: NSEvent) {
        if let window, let shieldCursor = MN4CursorShieldNSView.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        if let window, let shieldCursor = MN4CursorShieldNSView.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        super.mouseMoved(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        let session = ReaderAnnotationSessionController.shared
        session.clearCrossPaneTextSelections(exceptDocumentID: readerDocumentID, excludingTextView: self)

        if readerToolMode == .hand {
            window?.makeFirstResponder(self)
            session.pendingSelection = nil
            if selectedRange().length > 0 {
                setSelectedRange(NSRange(location: 0, length: 0))
            }
            onCommitExcerptClearSelection?()
            handPanStartScreenPoint = NSEvent.mouseLocation
            NSCursor.closedHand.set()
            return
        }

        let localPt = convert(event.locationInWindow, from: nil)
        var hitLink = false
        var hitExcerptRange: NSRange? = nil
        var hitExcerptID: String? = nil
        if let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 {
            let containerPt = CGPoint(x: localPt.x - textContainerOrigin.x, y: localPt.y - textContainerOrigin.y)
            var fraction: CGFloat = 0
            let charIdx = lm.characterIndex(for: containerPt, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
            if charIdx < ts.length {
                if ts.attribute(.link, at: charIdx, effectiveRange: nil) != nil {
                    hitLink = true
                } else {
                    var effRange = NSRange(location: 0, length: 0)
                    if let exID = ts.attribute(.aexusExcerptID, at: charIdx, effectiveRange: &effRange) as? String,
                       effRange.length > 0 {
                        let glyphRange = lm.glyphRange(forCharacterRange: effRange, actualCharacterRange: nil)
                        let bounding = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
                        if bounding.insetBy(dx: -4, dy: -4).contains(containerPt) {
                            hitExcerptRange = effRange
                            hitExcerptID = exID
                        }
                    }
                }
            }
        }
        if !hitLink {
            session.pendingSelection = nil
        }

        super.mouseDown(with: event)

        if selectedRange().length == 0 {
            if !hitLink, let hitRange = hitExcerptRange, hitRange.location + hitRange.length <= (string as NSString).length {
                setSelectedRange(hitRange)
                if let hitExcerptID { onClickedExistingExcerptID?(hitExcerptID) }
                return
            }
            if !hitLink {
                session.pendingSelection = nil
            }
            onCommitExcerptClearSelection?()
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        if readerToolMode == .hand {
            if let prev = handPanStartScreenPoint, let scrollView = enclosingScrollView {
                let cur = NSEvent.mouseLocation
                let dx = cur.x - prev.x
                let dy = cur.y - prev.y
                let clip = scrollView.contentView
                var newOrigin = clip.bounds.origin
                newOrigin.x -= dx
                newOrigin.y += dy
                let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
                newOrigin.y = max(0, min(maxY, newOrigin.y))
                newOrigin.x = max(0, newOrigin.x)
                clip.scroll(to: newOrigin)
                scrollView.reflectScrolledClipView(clip)
                handPanStartScreenPoint = cur
            }
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        if readerToolMode == .hand {
            handPanStartScreenPoint = nil
            NSCursor.openHand.set()
            return
        }
        super.mouseUp(with: event)
    }
}

class MarginReaderScrollView: NSScrollView {
    var readerDocumentID: String = ""
    private(set) var readerTextLayoutRevision = UUID()
    private(set) var readerTextUTF16Length = 0
    private(set) var readerTextSourceDigest = ""
    private var readerTextFingerprintIdentity = ""
    var readerTextSurfacesProvider: (() -> [EPUBRichTextSurface])?

    var readerTextSurfaces: [EPUBRichTextSurface] {
        if let readerTextSurfacesProvider { return readerTextSurfacesProvider() }
        guard let text = documentView as? MarginReaderSelectableTextView,
              !text.isHidden, text.bounds.width > 0, text.bounds.height > 0 else { return [] }
        return [EPUBRichTextSurface(textView: text, documentID: text.readerDocumentID,
            sourceIdentity: text.readerSourceIdentity, utf16Length: readerTextUTF16Length,
            sourceTextDigest: readerTextSourceDigest, sectionIndex: text.readerPageIndex, sourceRange: NSRange(location: 0, length: text.textStorage?.length ?? 0),
            pageOrdinal: 0, layoutRevision: readerTextLayoutRevision,
            chapterSize: text.bounds.size, chapterFrame: CGRect(origin: .zero, size: text.bounds.size))]
    }

    func updateReaderTextFingerprint(plainText: @autoclosure () -> String, identity: String) {
        guard readerTextFingerprintIdentity != identity || readerTextSourceDigest.isEmpty else { return }
        let fingerprint = EPUBRichTextSourceFingerprint(plainText: plainText())
        readerTextFingerprintIdentity = identity
        readerTextUTF16Length = fingerprint.utf16Length
        readerTextSourceDigest = fingerprint.digest
    }

    func markReaderTextSurfacesChanged() {
        readerTextLayoutRevision = UUID()
        NotificationCenter.default.post(name: .readerRichTextSurfacesDidChange, object: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { markReaderTextSurfacesChanged() }
    }
    var readerDisplayMode: ReaderDisplayMode = .continuous {
        didSet {
            if oldValue != readerDisplayMode {
                wheelDistance = 0
                didTurnInGesture = false
            }
        }
    }
    var onViewportBoundary: ((Int) -> Void)?
    private var wheelDistance: CGFloat = 0
    private var continuousBoundaryDelta: CGFloat = 0
    private var didTurnInGesture = false
    private var didCrossContinuousBoundaryInGesture = false
    private var lastWheelTimestamp: TimeInterval = 0
    private var lastWheelTurnTimestamp: TimeInterval = 0

    // Rich text persists chapter/source positions, not layout-dependent page counts.
    // A PDF two-page preference falls back to single viewport paging here.
    private var usesViewportPaging: Bool { readerDisplayMode != .continuous }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        let hasSelection = (documentView as? NSTextView)?.selectedRange().length ?? 0
        if handleViewportPagingKey(event, hasTextSelection: hasSelection > 0) { return }
        super.keyDown(with: event)
    }

    func handleViewportPagingKey(_ event: NSEvent, hasTextSelection: Bool) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let isShift = event.modifierFlags.contains(.shift)
        if !usesViewportPaging {
            if let textView = documentView as? NSTextView, let container = textView.textContainer {
                textView.layoutManager?.ensureLayout(for: container)
            }
            let viewport = contentView.bounds
            let maxY = max(0, (documentView?.frame.height ?? 0) - viewport.height)
            let curY = viewport.origin.y
            let lineStep: CGFloat = 56
            switch event.keyCode {
            case 116 where !isShift: // Page Up
                if curY <= 1.5 { onViewportBoundary?(-1) } else { pageViewport(-1) }
                return true
            case 121 where !isShift: // Page Down
                if curY >= maxY - 1.5 { onViewportBoundary?(1) } else { pageViewport(1) }
                return true
            case 49 where !hasTextSelection: // Space / Shift-Space
                if isShift {
                    if curY <= 1.5 { onViewportBoundary?(-1) } else { pageViewport(-1) }
                } else {
                    if curY >= maxY - 1.5 { onViewportBoundary?(1) } else { pageViewport(1) }
                }
                return true
            case 126 where !isShift && !hasTextSelection: // Up Arrow
                if curY <= 1.5 {
                    onViewportBoundary?(-1)
                } else {
                    contentView.scroll(to: NSPoint(x: viewport.origin.x, y: max(0, curY - lineStep)))
                    reflectScrolledClipView(contentView)
                }
                return true
            case 125 where !isShift && !hasTextSelection: // Down Arrow
                if curY >= maxY - 1.5 {
                    onViewportBoundary?(1)
                } else {
                    contentView.scroll(to: NSPoint(x: viewport.origin.x, y: min(maxY, curY + lineStep)))
                    reflectScrolledClipView(contentView)
                }
                return true
            default:
                return false
            }
        }
        switch event.keyCode {
        case 116 where !isShift: // Page Up
            pageViewport(-1)
        case 121 where !isShift: // Page Down
            pageViewport(1)
        case 49 where !hasTextSelection: // Space / Shift-Space
            pageViewport(isShift ? -1 : 1)
        case 123 where !isShift && !hasTextSelection:
            pageViewport(-1)
        case 124 where !isShift && !hasTextSelection:
            pageViewport(1)
        default:
            return false
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.scrollWheel(with: event)
            return
        }
        if !usesViewportPaging {
            handleContinuousScrollWheel(with: event)
            return
        }
        // One trackpad gesture advances one viewport; momentum must not skip text.
        guard event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.began) || event.timestamp - lastWheelTimestamp > 0.25 {
            wheelDistance = 0
            didTurnInGesture = false
        }
        lastWheelTimestamp = event.timestamp
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX : event.scrollingDeltaY
        guard delta.isFinite, abs(delta) > 0.01 else { return }
        if !event.hasPreciseScrollingDeltas {
            guard event.timestamp - lastWheelTurnTimestamp >= 0.12 else { return }
            lastWheelTurnTimestamp = event.timestamp
            pageViewport(delta < 0 ? 1 : -1)
            return
        }
        guard !didTurnInGesture else { return }
        if wheelDistance * delta < 0 { wheelDistance = 0 }
        wheelDistance += delta
        guard abs(wheelDistance) >= 24 else { return }
        didTurnInGesture = true
        lastWheelTurnTimestamp = event.timestamp
        pageViewport(wheelDistance < 0 ? 1 : -1)
    }

    private func handleContinuousScrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) ||
            (event.phase.isEmpty && event.momentumPhase.isEmpty &&
             event.timestamp > 0 && event.timestamp - lastWheelTimestamp > 0.30) {
            continuousBoundaryDelta = 0
            didCrossContinuousBoundaryInGesture = false
        }
        if event.timestamp > 0 {
            lastWheelTimestamp = event.timestamp
        }

        let deltaY = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY
        guard deltaY.isFinite, abs(deltaY) > 0.001, let onViewportBoundary else {
            super.scrollWheel(with: event)
            return
        }

        let viewportHeight = contentView.bounds.height
        let contentHeight = documentView?.frame.height ?? 0
        let maxY = max(0, contentHeight - viewportHeight)
        let curY = contentView.bounds.origin.y
        let scrollingDown = deltaY < 0
        let atBottomEdge = curY >= maxY - 1.5
        let atTopEdge = curY <= 1.5

        if (scrollingDown && atBottomEdge) || (!scrollingDown && atTopEdge) {
            // Strictly block momentum inertia after crossing a chapter boundary so a flick
            // NEVER rockets through multiple chapters.
            if !event.momentumPhase.isEmpty {
                if didCrossContinuousBoundaryInGesture || (event.timestamp > 0 && event.timestamp - lastWheelTurnTimestamp < 0.35) {
                    return
                }
            }
            if !event.hasPreciseScrollingDeltas {
                if event.timestamp > lastWheelTurnTimestamp && event.timestamp - lastWheelTurnTimestamp < 0.08 {
                    return
                }
                lastWheelTurnTimestamp = event.timestamp
                continuousBoundaryDelta = 0
                didCrossContinuousBoundaryInGesture = true
                onViewportBoundary(scrollingDown ? 1 : -1)
                return
            }
            // Active finger drags (.changed) glide across short front-matter (Cover->Title->TOC->Ch1)
            // with a clean 0.18s throttle instead of stalling until finger lift.
            if didCrossContinuousBoundaryInGesture && !event.phase.isEmpty {
                if event.timestamp > 0 && event.timestamp - lastWheelTurnTimestamp < 0.18 {
                    return
                }
            }
            if continuousBoundaryDelta * deltaY < 0 {
                continuousBoundaryDelta = 0
            }
            continuousBoundaryDelta += deltaY
            let threshold: CGFloat = event.phase.isEmpty ? 6 : (didCrossContinuousBoundaryInGesture ? 28 : 18)
            if abs(continuousBoundaryDelta) >= threshold {
                continuousBoundaryDelta = 0
                didCrossContinuousBoundaryInGesture = true
                lastWheelTurnTimestamp = event.timestamp
                onViewportBoundary(scrollingDown ? 1 : -1)
            }
            return
        }

        continuousBoundaryDelta = 0
        // Preserve the chapter latch until a genuinely new gesture begins.
        if !event.momentumPhase.isEmpty && didCrossContinuousBoundaryInGesture { return }
        super.scrollWheel(with: event)
    }

    func pageViewport(_ direction: Int) {
        guard let textView = documentView as? NSTextView else { return }
        if let textContainer = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: textContainer)
        }
        let viewport = contentView.bounds
        guard viewport.height > 1, viewport.height.isFinite else { return }
        let maximumY = max(0, textView.frame.height - viewport.height)
        let currentY = max(0, min(maximumY, viewport.origin.y))
        // Share the same measured page map with the bottom rail and CLI inspection.
        let pagination = EPUBViewportPagination(contentHeight: textView.frame.height, viewportHeight: viewport.height)
        let targetPage = pagination.pageIndex(at: currentY) + (direction < 0 ? -1 : 1)
        let targetY = pagination.offset(for: targetPage)
        if abs(targetY - currentY) < 0.5 {
            onViewportBoundary?(direction)
            return
        }
        contentView.scroll(to: NSPoint(x: viewport.origin.x, y: targetY))
        reflectScrolledClipView(contentView)
    }

    override func mouseDown(with event: NSEvent) {
        let session = ReaderAnnotationSessionController.shared
        session.clearCrossPaneTextSelections(exceptDocumentID: readerDocumentID)
        session.pendingSelection = nil
        if let tv = documentView as? MarginReaderSelectableTextView {
            if tv.selectedRange().length > 0 {
                tv.setSelectedRange(NSRange(location: 0, length: 0))
            }
            tv.onCommitExcerptClearSelection?()
        }
        super.mouseDown(with: event)
    }
}

struct NativeRichTextSelectableSheet: NSViewRepresentable {
    let attributedContent: NSAttributedString
    var contentCacheKey: String = ""
    let paperColor: NSColor
    let backdropColor: NSColor
    var paperBorderColor: NSColor = MarginTokens.palette(for: .lightWhite).divider.nsColor
    let horizontalInset: CGFloat
    var verticalInset: CGFloat = 40
    // Total bottom clearance for fixed-page content: 61 pt rail + 4 pt badge overhang + 8 pt reading gap.
    // Continuous readers keep their native overlapping chrome; EPUB page wrappers consume this value.
    var bottomReadingInset: CGFloat = 0
    var preferredMaxPaperWidth: CGFloat = 820
    var isSmartCropped: Bool = false
    var documentID: String = ""
    var readerSourceIdentity: String = ""
    var pageIndex: Int = 0
    var readerToolMode: ReaderToolMode = .selectText
    var readerDisplayMode: ReaderDisplayMode = .continuous
    var readerBrightness: Double = 1
    var nativeIdentifier: String = ""
    var sectionIdentity: String = ""
    var clearSelectionToken: UUID = UUID()
    var scrollToSubstring: String = ""
    var scrollToCharacterRange: NSRange? = nil
    var scrollToGeometryAnchor: ReaderTextGeometryAnchor? = nil
    var scrollTrigger: UUID = UUID()
    var scrollToStartTrigger: UUID? = nil
    var scrollToEndTrigger: UUID? = nil
    var initialCharacterOffset: Int? = nil
    var initialScrollFraction: Double? = nil
    var scrollToFraction: Double? = nil
    var scrollToFractionTrigger: UUID? = nil
    var viewportStepDirection: Int = 0
    var viewportStepTrigger: UUID? = nil
    var onViewportChanged: ((EPUBViewportMetrics) -> Void)? = nil
    var onTextSourceFingerprintChanged: ((Int, String) -> Void)? = nil
    var onViewportBoundary: ((Int) -> Void)? = nil
    var onOpenLink: ((String, Int) -> Bool)? = nil
    var onResolveSelectionSectionAndRange: ((NSRange) -> (sectionIndex: Int, localRange: NSRange, sourceVersion: NativeReaderSourceVersion?))? = nil
    var continuousHighlightKey: String = ""
    var continuousExcerpts: [Excerpt] = []
    var continuousSectionSpans: [EPUBContinuousSectionSpan] = []
    var continuousShowAnnotations: Bool = true
    var continuousRecallMask: Bool = false
    var continuousTheme: ThemePreset = .lightWhite
    var continuousSourceVersion: NativeReaderSourceVersion? = nil
    var continuousDatabase: MarginDatabase? = nil
    var onSelectionRangeChanged: ((NSRange) -> Void)? = nil
    let onSelectionChanged: (String, CGRect) -> Void
    var onClickedExistingExcerptID: ((String) -> Void)? = nil
    var onClearSelectionState: (() -> Void)? = nil
    var onResolvedPulseRectInSheet: ((CGRect, UUID) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectionChanged: onSelectionChanged)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = MarginReaderScrollView()
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.readerDocumentID = documentID
        scrollView.readerDisplayMode = readerDisplayMode
        scrollView.onViewportBoundary = onViewportBoundary
        scrollView.hasVerticalScroller = readerDisplayMode == .continuous
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = backdropColor

        let textView = MarginReaderSelectableTextView()
        if !nativeIdentifier.isEmpty {
            textView.identifier = NSUserInterfaceItemIdentifier(nativeIdentifier)
            textView.setAccessibilityIdentifier(nativeIdentifier)
        }
        textView.readerDocumentID = documentID
        textView.readerSourceIdentity = readerSourceIdentity
        textView.readerPageIndex = pageIndex
        textView.readerToolMode = readerToolMode
        textView.readerBrightness = CGFloat(readerBrightness)
        textView.onCommitExcerptClearSelection = onClearSelectionState
        textView.onClickedExistingExcerptID = onClickedExistingExcerptID
        textView.onResolveSelectionSectionAndRange = onResolveSelectionSectionAndRange
        textView.paperSheetColor = paperColor
        textView.sheetBackdropColor = backdropColor
        textView.paperBorderColor = paperBorderColor
        textView.baseHorizontalPadding = horizontalInset
        textView.baseVerticalPadding = verticalInset
        textView.preferredMaxPaperWidth = preferredMaxPaperWidth
        textView.isSmartCropped = isSmartCropped
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = true
        textView.drawsBackground = true
        textView.backgroundColor = paperColor
        textView.textContainerInset = NSSize(width: horizontalInset, height: verticalInset)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 680, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator

        scrollView.documentView = textView
        textView.syncBookPageInsets()
        context.coordinator.textView = textView
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.onClearSelectionState = onClearSelectionState
        context.coordinator.viewportObserver.attach(to: scrollView)
        let coord = context.coordinator
        coord.viewportObserver.onMetrics = { [weak coord] metrics in
            guard let coord else { return }
            coord.handleScrollDismissIfNeeded(scrollOffsetY: metrics.scrollOffsetY)
            coord.onViewportChanged?(metrics)
        }
        context.coordinator.onViewportChanged = onViewportChanged
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onSelectionChanged = onSelectionChanged
        context.coordinator.onSelectionRangeChanged = onSelectionRangeChanged
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.onClearSelectionState = onClearSelectionState
        context.coordinator.onViewportChanged = onViewportChanged
        let coord = context.coordinator
        let effectiveKey = contentCacheKey.isEmpty ? "\(sectionIdentity)#\(attributedContent.length)" : contentCacheKey
        let sectionDidChange = (context.coordinator.lastSectionIdentity != sectionIdentity)
        let contentDidChange = context.coordinator.lastContentCacheKey != effectiveKey
        let geometryKey = "\(horizontalInset)|\(verticalInset)|\(preferredMaxPaperWidth)|\(isSmartCropped)"
        let geometryDidChange = context.coordinator.lastGeometryKey != geometryKey
        let anchorBeforeUpdate = !sectionDidChange && (contentDidChange || geometryDidChange)
            ? context.coordinator.viewportObserver.captureAnchor() : nil
        if let mScroll = scrollView as? MarginReaderScrollView {
            mScroll.readerDocumentID = documentID
            mScroll.readerDisplayMode = readerDisplayMode
            mScroll.onViewportBoundary = onViewportBoundary
            mScroll.hasVerticalScroller = readerDisplayMode == .continuous
            let targetBottomInset: CGFloat = readerDisplayMode == .continuous ? max(0, bottomReadingInset) : 0
            if abs(mScroll.contentInsets.bottom - targetBottomInset) > 0.5 {
                mScroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: targetBottomInset, right: 0)
            }
        }
        scrollView.backgroundColor = backdropColor
        guard let textView = scrollView.documentView as? NSTextView else { return }
        textView.backgroundColor = paperColor
        if let readerTV = textView as? MarginReaderSelectableTextView {
            readerTV.readerDocumentID = documentID
            readerTV.readerSourceIdentity = readerSourceIdentity
            readerTV.readerPageIndex = pageIndex
            readerTV.readerToolMode = readerToolMode
            readerTV.readerBrightness = CGFloat(readerBrightness)
            readerTV.onCommitExcerptClearSelection = onClearSelectionState
            readerTV.onClickedExistingExcerptID = onClickedExistingExcerptID
            readerTV.onResolveSelectionSectionAndRange = onResolveSelectionSectionAndRange
            readerTV.paperSheetColor = paperColor
            readerTV.sheetBackdropColor = backdropColor
            readerTV.paperBorderColor = paperBorderColor
            readerTV.baseHorizontalPadding = horizontalInset
            readerTV.baseVerticalPadding = verticalInset
            readerTV.preferredMaxPaperWidth = preferredMaxPaperWidth
            readerTV.isSmartCropped = isSmartCropped
            readerTV.syncBookPageInsets()
            readerTV.needsDisplay = true
        } else {
            textView.textContainerInset = NSSize(width: horizontalInset, height: verticalInset)
        }

        if sectionDidChange || contentDidChange {
            let sourceKey = readerSourceIdentity.isEmpty ? effectiveKey : "\(sectionIdentity)|\(readerSourceIdentity)"
            if let readerScroll = scrollView as? MarginReaderScrollView {
                readerScroll.updateReaderTextFingerprint(plainText: attributedContent.string, identity: sourceKey)
                let length = readerScroll.readerTextUTF16Length
                let digest = readerScroll.readerTextSourceDigest
                let callback = onTextSourceFingerprintChanged
                DispatchQueue.main.async { callback?(length, digest) }
            }
        }
        context.coordinator.lastGeometryKey = geometryKey
        context.coordinator.viewportObserver.beginUpdate(reset: sectionDidChange)
        defer {
            context.coordinator.viewportObserver.endUpdate()
            if sectionDidChange || contentDidChange || geometryDidChange {
                (scrollView as? MarginReaderScrollView)?.markReaderTextSurfacesChanged()
            }
        }
        if sectionDidChange {
            context.coordinator.lastSectionIdentity = sectionIdentity
            context.coordinator.lastContentCacheKey = effectiveKey
            context.coordinator.isProgrammaticSelectionSync = true
            textView.textStorage?.setAttributedString(attributedContent)
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            context.coordinator.isProgrammaticSelectionSync = false
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            if !context.coordinator.hasAppliedInitialPosition, let initialCharacterOffset {
                context.coordinator.viewportObserver.restoreWhenReady(
                    characterOffset: initialCharacterOffset, fraction: initialScrollFraction ?? 0
                )
            } else {
                // Reassert chapter start after TextKit has sized the document view.
                // Insertion-point scrolling during initial sizing can consume top padding.
                context.coordinator.viewportObserver.seekWhenReady(fraction: 0)
            }
            context.coordinator.hasAppliedInitialPosition = true
        } else if contentDidChange {
            context.coordinator.lastContentCacheKey = effectiveKey
            let savedSelection = textView.selectedRange()
            context.coordinator.isProgrammaticSelectionSync = true
            textView.textStorage?.setAttributedString(attributedContent)
            if savedSelection.location + savedSelection.length <= attributedContent.length {
                textView.setSelectedRange(savedSelection)
            }
            context.coordinator.isProgrammaticSelectionSync = false
        }

        if let anchor = anchorBeforeUpdate {
            context.coordinator.viewportObserver.restoreWhenReady(
                characterOffset: anchor.characterOffset, fraction: anchor.fraction, lineOffset: anchor.lineOffset
            )
        }

        if let startTrigger = scrollToStartTrigger,
           context.coordinator.lastScrollToStartTrigger != startTrigger {
            context.coordinator.lastScrollToStartTrigger = startTrigger
            context.coordinator.viewportObserver.seekWhenReady(fraction: 0)
        }

        if let endTrigger = scrollToEndTrigger,
           context.coordinator.lastScrollToEndTrigger != endTrigger {
            context.coordinator.lastScrollToEndTrigger = endTrigger
            context.coordinator.viewportObserver.seekWhenReady(fraction: 1)
        }

        if let trigger = scrollToFractionTrigger, let fraction = scrollToFraction,
           context.coordinator.lastScrollToFractionTrigger != trigger {
            context.coordinator.lastScrollToFractionTrigger = trigger
            context.coordinator.viewportObserver.seekWhenReady(fraction: fraction)
        }

        if let trigger = viewportStepTrigger, viewportStepDirection != 0,
           context.coordinator.lastViewportStepTrigger != trigger {
            context.coordinator.lastViewportStepTrigger = trigger
            let direction = viewportStepDirection
            DispatchQueue.main.async { [weak scrollView] in
                (scrollView as? MarginReaderScrollView)?.pageViewport(direction)
            }
        }

        if context.coordinator.lastClearSelectionToken != clearSelectionToken {
            context.coordinator.lastClearSelectionToken = clearSelectionToken
            if textView.selectedRange().length > 0 {
                context.coordinator.isProgrammaticSelectionSync = true
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                context.coordinator.isProgrammaticSelectionSync = false
            }
        }

        if !continuousHighlightKey.isEmpty,
           sectionDidChange || contentDidChange || context.coordinator.lastContinuousHighlightKey != continuousHighlightKey {
            context.coordinator.lastContinuousHighlightKey = continuousHighlightKey
            if sectionDidChange || contentDidChange { coord.continuousHighlightRanges.removeAll() }
            applyContinuousHighlightsInPlace(on: textView, coordinator: coord)
        }

        if context.coordinator.lastScrollTrigger != scrollTrigger {
            let needle = scrollToSubstring.trimmingCharacters(in: .whitespacesAndNewlines)
            if !needle.isEmpty || scrollToCharacterRange != nil {
                // First-mount scroll race guard: if bounds aren't laid out yet, retry on next runloop tick
                // instead of consuming `lastScrollTrigger` and silently dropping the jump!
                if textView.bounds.width <= 10 || scrollView.contentView.bounds.height <= 10 {
                    let targetRange = scrollToCharacterRange
                    let targetNeedle = needle
                    let triggerID = scrollTrigger
                    let geometryAnchor = scrollToGeometryAnchor
                    let pulseCallback = onResolvedPulseRectInSheet
                    let spans = continuousSectionSpans
                    DispatchQueue.main.async { [weak scrollView, weak textView, weak coordinator = context.coordinator] in
                        guard let scrollView, let textView, let coordinator,
                              coordinator.lastScrollTrigger != triggerID else { return }
                        coordinator.lastScrollTrigger = triggerID
                        Self.executeTextViewScroll(
                            scrollView: scrollView,
                            textView: textView,
                            coordinator: coordinator,
                            scrollToCharacterRange: targetRange,
                            needle: targetNeedle,
                            scrollToGeometryAnchor: geometryAnchor,
                            scrollTrigger: triggerID,
                            continuousSectionSpans: spans,
                            onResolvedPulseRectInSheet: pulseCallback
                        )
                    }
                } else {
                    context.coordinator.lastScrollTrigger = scrollTrigger
                    Self.executeTextViewScroll(
                        scrollView: scrollView,
                        textView: textView,
                        coordinator: context.coordinator,
                        scrollToCharacterRange: scrollToCharacterRange,
                        needle: needle,
                        scrollToGeometryAnchor: scrollToGeometryAnchor,
                        scrollTrigger: scrollTrigger,
                        continuousSectionSpans: continuousSectionSpans,
                        onResolvedPulseRectInSheet: onResolvedPulseRectInSheet
                    )
                }
            } else {
                context.coordinator.lastScrollTrigger = scrollTrigger
            }
        }
    }

    private func applyContinuousHighlightsInPlace(on textView: NSTextView, coordinator: Coordinator) {
        let shouldApply = continuousShowAnnotations && !continuousExcerpts.isEmpty
        guard shouldApply || !coordinator.continuousHighlightRanges.isEmpty,
              let storage = textView.textStorage, storage.length > 0 else { return }
        let textInk = MarginTokens.readerPaperInk(for: continuousTheme).nsColor

        storage.beginEditing()
        defer {
            storage.endEditing()
            textView.needsDisplay = true
        }
        // Clear previous excerpt highlights & recall masks surgically in-place without touching fonts/images/tables.
        for range in coordinator.continuousHighlightRanges {
            guard range.location <= storage.length, range.length <= storage.length - range.location else { continue }
            storage.removeAttribute(.aexusExcerptID, range: range)
            storage.removeAttribute(.backgroundColor, range: range)
            storage.addAttribute(.foregroundColor, value: textInk, range: range)
        }

        coordinator.continuousHighlightRanges.removeAll(keepingCapacity: shouldApply)
        guard shouldApply else { return }
        let nsStr = storage.mutableString

        for ex in continuousExcerpts where !ex.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard continuousSectionSpans.indices.contains(ex.pageIndex) else { continue }
            let secRange = continuousSectionSpans[ex.pageIndex].globalUTF16Range
            var targetRange = NSRange(location: NSNotFound, length: 0)
            if let db = continuousDatabase,
               let anchor = EPUBExcerptTextAnchor.load(excerptID: ex.id, database: db),
               anchor.matches(sectionIndex: ex.pageIndex, version: continuousSourceVersion) {
                let loc = secRange.location + anchor.range.location
                if loc >= secRange.location && loc + anchor.range.length <= NSMaxRange(secRange) {
                    targetRange = NSRange(location: loc, length: anchor.range.length)
                }
            }
            if targetRange.location == NSNotFound {
                let needle = ex.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let found = nsStr.range(of: needle, options: [], range: secRange)
                if found.location != NSNotFound {
                    targetRange = found
                } else if needle.count > 24 {
                    targetRange = nsStr.range(of: String(needle.prefix(24)), options: [], range: secRange)
                }
            }
            guard targetRange.location != NSNotFound, targetRange.length > 0,
                  NSMaxRange(targetRange) <= storage.length else { continue }

            let swatch = MarginTokens.swatch(ex.colorIndex)
            if continuousRecallMask {
                let maskColor = swatch.cardHeader.withOpacity(0.92).nsColor
                storage.addAttribute(.backgroundColor, value: maskColor, range: targetRange)
                storage.addAttribute(.foregroundColor, value: maskColor, range: targetRange)
            } else {
                let fill = MarginTokens.readerHighlightFill(
                    colorIndex: ex.colorIndex,
                    theme: continuousTheme,
                    selected: false
                ).nsColor
                storage.addAttribute(.backgroundColor, value: fill, range: targetRange)
            }
            storage.addAttribute(.aexusExcerptID, value: ex.id, range: targetRange)
            coordinator.continuousHighlightRanges.append(targetRange)
        }
    }

    private static func executeTextViewScroll(
        scrollView: NSScrollView,
        textView: NSTextView,
        coordinator: Coordinator,
        scrollToCharacterRange: NSRange?,
        needle: String,
        scrollToGeometryAnchor: ReaderTextGeometryAnchor?,
        scrollTrigger: UUID,
        continuousSectionSpans: [EPUBContinuousSectionSpan] = [],
        onResolvedPulseRectInSheet: ((CGRect, UUID) -> Void)?
    ) {
        let ns = textView.string as NSString
        var range: NSRange
        if let sourceRange = scrollToCharacterRange, sourceRange.location >= 0,
           sourceRange.location <= ns.length, sourceRange.length <= ns.length - sourceRange.location {
            range = sourceRange
        } else {
            range = needle.isEmpty ? NSRange(location: NSNotFound, length: 0)
                : ns.range(of: needle, options: .caseInsensitive)
        }
        if range.location == NSNotFound && needle.count > 36 {
            range = ns.range(of: String(needle.prefix(36)), options: .caseInsensitive)
        }
        guard range.location != NSNotFound else { return }
        coordinator.viewportObserver.cancelPendingRestoration()
        guard let layoutManager = textView.layoutManager, let textContainer = textView.textContainer else {
            if range.length > 0 { textView.scrollRangeToVisible(range) }
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textView.textContainerOrigin
        let maxY = max(0, textView.frame.height - scrollView.contentView.bounds.height)

        if range.length == 0 {
            let targetY: CGFloat
            if range.location == 0 {
                // Chapter 0 / Cover always lands cleanly at exact top (`scrollY = 0`).
                targetY = 0
            } else {
                let targetLoc = min(max(0, range.location), max(0, ns.length - 1))
                let glyphIdx = layoutManager.glyphIndexForCharacter(at: targetLoc)
                var lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: nil)
                lineRect.origin.y += origin.y
                // Land strictly inside the target section (never 12pt above on the previous chapter's separator).
                targetY = min(max(0, ceil(lineRect.minY) + 1), maxY)
            }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            glyphRect.origin.x += origin.x
            glyphRect.origin.y += origin.y

            // Keep viewport.minY inside the target chapter so TOC highlight, footer badge, and pulse label
            // never report off-by-one (chapterIndex - 1) from pulling the previous chapter's separator into view.
            var sectionFloorY: CGFloat = 0
            if let span = continuousSectionSpans.last(where: { $0.globalUTF16Range.location <= range.location }),
               span.sectionIndex > 0 {
                let secLoc = min(max(0, span.globalUTF16Range.location), max(0, ns.length - 1))
                let secGlyph = layoutManager.glyphIndexForCharacter(at: secLoc)
                let secRect = layoutManager.lineFragmentRect(forGlyphAt: secGlyph, effectiveRange: nil)
                sectionFloorY = ceil(secRect.minY + origin.y) + 1
            }
            let preferredY = glyphRect.minY - max(24, scrollView.contentView.bounds.height * 0.22)
            let targetY = min(max(sectionFloorY, preferredY), maxY)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)

            let geometryRect = scrollToGeometryAnchor.flatMap { geometry in
                guard let surface = (scrollView as? MarginReaderScrollView)?.readerTextSurfaces.first else { return nil as CGRect? }
                return surface.projectedRect(for: geometry, in: scrollView)
            }
            let rectInScrollView = geometryRect ?? scrollView.convert(glyphRect, from: textView)
            DispatchQueue.main.async {
                onResolvedPulseRectInSheet?(rectInScrollView, scrollTrigger)
            }
            textView.showFindIndicator(for: range)
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.viewportObserver.detach()
        (nsView.documentView as? NSTextView)?.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var textView: NSTextView?
        let viewportObserver = EPUBNativeViewportObserver()
        var lastSectionIdentity: String = ""
        var lastGeometryKey: String = ""
        var hasAppliedInitialPosition = false
        var lastScrollToFractionTrigger: UUID?
        var lastViewportStepTrigger: UUID?
        var lastContentCacheKey: String = ""
        var lastContinuousHighlightKey: String = ""
        var continuousHighlightRanges: [NSRange] = []
        var lastClearSelectionToken: UUID?
        var lastScrollTrigger: UUID?
        var lastScrollToStartTrigger: UUID?
        var lastScrollToEndTrigger: UUID?
        var isProgrammaticSelectionSync: Bool = false
        var onSelectionChanged: (String, CGRect) -> Void
        var onSelectionRangeChanged: ((NSRange) -> Void)?
        var onOpenLink: ((String, Int) -> Bool)?
        var onClearSelectionState: (() -> Void)?
        var onViewportChanged: ((EPUBViewportMetrics) -> Void)?
        private var lastObservedScrollY: Double?

        func handleScrollDismissIfNeeded(scrollOffsetY: Double) {
            if let prev = lastObservedScrollY, abs(scrollOffsetY - prev) > 6 {
                onClearSelectionState?()
            }
            lastObservedScrollY = scrollOffsetY
        }

        init(onSelectionChanged: @escaping (String, CGRect) -> Void) {
            self.onSelectionChanged = onSelectionChanged
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let href = (link as? URL)?.relativeString ?? (link as? String) else { return false }
            return onOpenLink?(href, charIndex) ?? false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView else { return }
            let range = tv.selectedRange()
            guard range.length > 0,
                  range.location + range.length <= (tv.string as NSString).length else {
                if !isProgrammaticSelectionSync,
                   let readerTV = tv as? MarginReaderSelectableTextView,
                   let pending = ReaderAnnotationSessionController.shared.pendingSelection,
                   pending.documentID == readerTV.readerDocumentID,
                   pending.sourceKind == .textSelection {
                    ReaderAnnotationSessionController.shared.pendingSelection = nil
                }
                onSelectionChanged("", .zero)
                return
            }
            if !isProgrammaticSelectionSync, let readerTV = tv as? MarginReaderSelectableTextView {
                if ReaderAnnotationSessionController.shared.pendingSelection != nil {
                    ReaderAnnotationSessionController.shared.pendingSelection = nil
                }
                ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
                ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: readerTV)
            }
            onSelectionRangeChanged?(range)
            let snippet = (tv.string as NSString).substring(with: range)
            var anchorRectInScroll: CGRect = .zero
            if let lm = tv.layoutManager,
               let tc = tv.textContainer,
               let scrollView = tv.enclosingScrollView {
                lm.ensureLayout(for: tc)
                let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var glyphRect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
                glyphRect.origin.x += tv.textContainerOrigin.x
                glyphRect.origin.y += tv.textContainerOrigin.y
                // Convert flipped textView rect into top-leading SwiftUI scrollView viewport coordinates
                let visible = scrollView.documentVisibleRect
                anchorRectInScroll = CGRect(
                    x: glyphRect.minX - visible.minX,
                    y: glyphRect.minY - visible.minY,
                    width: max(12, glyphRect.width),
                    height: max(16, glyphRect.height)
                )
            }
            onSelectionChanged(snippet, anchorRectInScroll)
        }
    }
}

// MARK: - 1:1 MarginNote 4 #24262B Dark Charcoal Floating Text Excerpt & Action Capsule (`R-01`)

struct FloatingHUDPointerTriangle: Shape {
    let pointingUp: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        if pointingUp {
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
        p.closeSubpath()
        return p
    }
}

struct FloatingTextExcerptBar: View {
    @ObservedObject var store: MarginWorkspaceStore
    var documentID: String = ""
    var pageIndex: Int = 0
    let selectedText: String
    var explicitExistingExcerptID: String? = nil
    var anchorRect: CGRect = .zero
    var containerSize: CGSize = .zero
    let onCreateExcerpt: (Int, Bool) -> Void
    var onExplicitAddToMindMap: ((Int) -> Void)? = nil
    let onDismiss: () -> Void
    var onCreateExcerptWithComment: ((Int, String) -> Void)? = nil
    var onSaveComment: ((Int, String) -> Bool)? = nil

    @State private var showAll16Colors: Bool = false
    @State private var showCommentComposer: Bool = false
    @State private var showOCRPreview: Bool = false
    @State private var isTranslationPresented: Bool = false
    @State private var draftComment: String = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editableOCRText: String = ""
    @State private var measuredBarSize: CGSize = .zero
    @State private var hoveredActionKey: String?

    private static let qbCornerRadius: CGFloat = MarginTokens.Radius.modal // Exact 12pt QBPopupMenu radius
    private static let qbTwoTierHeight: CGFloat = 66.5
    private var quickSwatchIndices: [Int] { [0, 1, 2, 3, 15, 8, 4, 6] }
    private var compactSlotWidth: CGFloat { 32 }
    private var narrowSlotWidth: CGFloat { 26 }
    private var hudPointerHeight: CGFloat { 6.5 }
    private var hudShadowPad: CGFloat {
        NSApplication.shared.activationPolicy() == .prohibited ? 4 : 0
    }
    private var hudHostInset: CGFloat {
        NSApplication.shared.activationPolicy() == .prohibited ? (MarginTokens.Spacing.xxs + 4) : 0
    }

    private var compactRowWidth: CGFloat {
        compactSlotWidth * 9
            + (MarginTokens.Stroke.hairline + 6)
            + MarginTokens.Spacing.sm * 2
    }

    private var focusedTargetNode: MindMapNode? {
        guard !store.isDocumentReaderVisible else { return nil }
        if let fid = store.focusedNodeID, let node = store.nodes.first(where: { $0.id == fid }) {
            return node
        }
        return store.nodes.max(by: { $0.updatedAt < $1.updatedAt }) ?? store.nodes.last
    }

    private var matchingExistingExcerpt: Excerpt? {
        if let explicitID = explicitExistingExcerptID,
           let matched = store.excerpts.first(where: { $0.id == explicitID }) {
            return matched
        }
        guard !documentID.isEmpty, let owner = store.readerAnnotationStudySetID else { return nil }
        let clean = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let candidates = store.excerpts.filter {
            $0.studySetID == owner && $0.documentID == documentID && $0.pageIndex == pageIndex
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let exact = candidates.filter { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == clean }
        if exact.count == 1 { return exact.first }
        guard exact.isEmpty else { return nil }
        let containing = candidates.filter {
            let text = $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.contains(clean) || clean.contains(text)
        }
        return containing.count == 1 ? containing.first : nil
    }

    private struct Placement {
        let center: CGPoint
        let isAboveAnchor: Bool
        let arrowOffsetX: CGFloat
    }

    var body: some View {
        let palette = store.palette
        let hudBg = palette.darkFloatingHUD.color
        let hudHoverBg = palette.darkFloatingHUDHover.color
        let hudText = palette.darkFloatingHUDText.color
        let hudMuted = palette.darkFloatingHUDSecondaryText.color
        let hudDiv = palette.darkFloatingHUDDivider.color
        let selectedColorIndex = matchingExistingExcerpt?.colorIndex ?? store.activeColorIndex

        GeometryReader { geometry in
            let viewport = containerSize.width > 0 && containerSize.height > 0 ? containerSize : geometry.size
            let outerWidth = min(max(1, viewport.width - MarginTokens.Spacing.md * 2), compactRowWidth + hudHostInset * 2)
            let barWidth = max(1, min(compactRowWidth, outerWidth - hudHostInset * 2))
            let paletteWidth = MarginTokens.Spacing.xl * 8 + MarginTokens.Spacing.xs * 7 + MarginTokens.Spacing.lg * 2
            let hasValidAnchor = anchorRect.width > 0 && anchorRect.height > 0 && viewport.width > 80 && viewport.height > 80
            let placement = hasValidAnchor
                ? computeClampedPlacement(anchor: anchorRect, viewport: viewport, barSize: measuredBarSize)
                : Placement(center: .zero, isAboveAnchor: true, arrowOffsetX: 0)

            let capsuleBody = VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    barActionItems(
                        slotWidth: compactSlotWidth,
                        hudText: hudText,
                        hudHoverBg: hudHoverBg,
                        hudDiv: hudDiv,
                        selectedColorIndex: selectedColorIndex
                    )
                    barActionItems(
                        slotWidth: narrowSlotWidth,
                        hudText: hudText,
                        hudHoverBg: hudHoverBg,
                        hudDiv: hudDiv,
                        selectedColorIndex: selectedColorIndex
                    )
                    ScrollView(.horizontal, showsIndicators: false) {
                        barActionItems(
                            slotWidth: narrowSlotWidth,
                            hudText: hudText,
                            hudHoverBg: hudHoverBg,
                            hudDiv: hudDiv,
                            selectedColorIndex: selectedColorIndex
                        )
                    }
                    .frame(width: barWidth, height: Self.qbTwoTierHeight)
                }
                .frame(width: barWidth, height: Self.qbTwoTierHeight)

                if showAll16Colors {
                    Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(spacing: MarginTokens.Spacing.xs) {
                            ForEach(0..<2, id: \.self) { row in
                                HStack(spacing: MarginTokens.Spacing.xs) {
                                    ForEach(0..<8, id: \.self) { col in
                                        let cIdx = row * 8 + col
                                        let sw = MarginTokens.swatch(cIdx)
                                        Button {
                                            applyColorOrCreateExcerpt(colorIdx: cIdx)
                                        } label: {
                                            MarginMN4SwatchDot(
                                                colorIndex: cIdx,
                                                size: MarginTokens.Spacing.xl,
                                                isSelected: selectedColorIndex == cIdx,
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

                if showOCRPreview {
                    Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        MN4ReaderVectorIcon(.visionOCR, size: 15, lineWidth: 1.50)
                            .foregroundStyle(hudText)
                        TextField(
                            "",
                            text: $editableOCRText,
                            prompt: Text("离线文本提取预览…").foregroundStyle(hudMuted)
                        )
                            .textFieldStyle(.plain)
                            .font(MarginTokens.Typography.subbarTitle)
                            .foregroundStyle(hudText)
                            .onSubmit { commitEditedOCRPreview() }
                        Button("摘录") { commitEditedOCRPreview() }
                            .buttonStyle(.plain)
                            .mn4ReaderPointingHand(enabled: !editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .font(MarginTokens.Typography.toolbarItem(selected: true))
                            .foregroundStyle(palette.accent.color)
                            .disabled(editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                    .frame(height: MarginTokens.docTabBarHeight)
                }

                if showCommentComposer {
                    Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        MarginMN4Icon(.excerptCommentBubble, size: 14.5, lineWidth: 1.50)
                            .foregroundStyle(hudMuted)
                        TextField(
                            "",
                            text: $draftComment,
                            prompt: Text("输入评论或 $LaTeX$ 批注…").foregroundStyle(hudMuted)
                        )
                            .textFieldStyle(.plain)
                            .font(MarginTokens.Typography.subbarTitle)
                            .foregroundStyle(hudText)
                            .onSubmit { commitCommentAction() }
                        Button("添加") { commitCommentAction() }
                            .buttonStyle(.plain)
                            .mn4ReaderPointingHand(enabled: !draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .font(MarginTokens.Typography.toolbarItem(selected: true))
                            .foregroundStyle(palette.accent.color)
                            .disabled(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                    .frame(height: MarginTokens.docTabBarHeight)
                }
            }
            .frame(width: barWidth)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous)
                        .fill(hudBg.opacity(0.92))
                }
                .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous)
                    .strokeBorder(hudDiv, lineWidth: MarginTokens.Stroke.hairline)
            )
            .mn4ReaderArrowCursor()

            let barHost = MN4HeadlessCompactHUDHost(palette: palette) {
                VStack(alignment: .center, spacing: 0) {
                    if !placement.isAboveAnchor {
                        pointerTriangle(pointingUp: true, offsetX: placement.arrowOffsetX, fill: hudBg)
                            .zIndex(1)
                    }

                    capsuleBody

                    if placement.isAboveAnchor {
                        pointerTriangle(pointingUp: false, offsetX: placement.arrowOffsetX, fill: hudBg)
                            .zIndex(1)
                    }
                }
                .mn4ReaderArrowCursor()
                .padding(hudShadowPad)
                .preferredColorScheme(.dark)
            }
            .background(ReaderLivePaletteGeometryMarker().allowsHitTesting(false))
            .background(
                GeometryReader { cardGeometry in
                    Color.clear
                        .onAppear { measuredBarSize = cardGeometry.size }
                        .onChange(of: cardGeometry.size) { _, size in measuredBarSize = size }
                }
            )

            if hasValidAnchor {
                barHost
                    .position(x: placement.center.x, y: placement.center.y)
                    .transition(.opacity)
            } else {
                VStack {
                    Spacer(minLength: 0)
                    barHost
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .padding(.bottom, MarginTokens.docTabBarHeight + MarginTokens.Spacing.xxl)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            editableOCRText = selectedText
            MarginLiveTelemetryBridge.shared.updateSelection(
                text: selectedText,
                documentID: documentID,
                pageIndex: pageIndex,
                rect: CodableRect(anchorRect, isNormalized: false)
            )
        }
        .onChange(of: selectedText) { _, newValue in
            editableOCRText = newValue
            isTranslationPresented = false
            MarginLiveTelemetryBridge.shared.updateSelection(
                text: newValue,
                documentID: documentID,
                pageIndex: pageIndex,
                rect: CodableRect(anchorRect, isNormalized: false)
            )
        }
        .onDisappear {
            MarginLiveTelemetryBridge.shared.clearSelection(forDocumentID: documentID)
        }
    }

    private func pointerTriangle(pointingUp: Bool, offsetX: CGFloat, fill: Color) -> some View {
        FloatingHUDPointerTriangle(pointingUp: pointingUp)
            .fill(fill)
            .frame(width: 13, height: hudPointerHeight)
            .offset(x: offsetX, y: pointingUp ? 0.5 : -0.5)
    }

    private func computeClampedPlacement(anchor: CGRect, viewport: CGSize, barSize: CGSize) -> Placement {
        let edge = MarginTokens.Spacing.md
        let availableWidth = max(1, viewport.width - edge * 2)
        let measuredWidth = min(availableWidth, compactRowWidth + hudHostInset * 2)
        let halfW = min(availableWidth, measuredWidth) * 0.5
        let naturalH = barSize.height > 0
            ? barSize.height
            : (Self.qbTwoTierHeight + hudPointerHeight + hudHostInset * 2)
        let halfH = naturalH * 0.5
        let minX = halfW + edge
        let maxX = max(minX, viewport.width - halfW - edge)
        let clampedX = min(max(minX, anchor.midX), maxX)
        let minY = halfH + MarginTokens.Spacing.sm
        let maxY = max(minY, viewport.height - halfH - MarginTokens.Spacing.sm)
        let aboveY = anchor.minY - halfH - MarginTokens.Spacing.xs
        let belowY = anchor.maxY + halfH + MarginTokens.Spacing.xs
        let isAbove: Bool
        let proposedY: CGFloat
        if aboveY >= minY {
            isAbove = true
            proposedY = aboveY
        } else if belowY <= maxY {
            isAbove = false
            proposedY = belowY
        } else {
            isAbove = anchor.midY >= viewport.height * 0.5
            proposedY = isAbove ? aboveY : belowY
        }
        let maxArrowShift = max(0, halfW - compactSlotWidth)
        let arrowOffset = min(maxArrowShift, max(-maxArrowShift, anchor.midX - clampedX))
        return Placement(
            center: CGPoint(x: clampedX, y: min(max(minY, proposedY), maxY)),
            isAboveAnchor: isAbove,
            arrowOffsetX: arrowOffset
        )
    }

    @ViewBuilder
    private func barActionItems(
        slotWidth: CGFloat,
        hudText: Color,
        hudHoverBg: Color,
        hudDiv: Color,
        selectedColorIndex: Int
    ) -> some View {
        VStack(spacing: 0) {
            // Tier 1: 8 MN4 QBPopupMenu Quick Swatches + 16-Color Grid Toggle (32pt)
            HStack(spacing: 0) {
                ForEach(quickSwatchIndices, id: \.self) { idx in
                    let sw = MarginTokens.swatch(idx)
                    Button {
                        applyColorOrCreateExcerpt(colorIdx: idx)
                    } label: {
                        MarginMN4SwatchDot(
                            colorIndex: idx,
                            size: 16,
                            isSelected: selectedColorIndex == idx,
                            onDarkSurface: true
                        )
                        .frame(width: slotWidth, height: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand()
                    .help("以\(sw.name)高亮摘录")
                }

                Button {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        showAll16Colors.toggle()
                        if showAll16Colors {
                            showCommentComposer = false
                            showOCRPreview = false
                        }
                    }
                } label: {
                    hudIconSlot(
                        MarginMN4Icon(showAll16Colors ? .chevronUp : .gridView, size: 16.5, lineWidth: 1.50),
                        slotWidth: slotWidth,
                        tint: showAll16Colors ? store.palette.accent.color : store.palette.darkFloatingHUDSecondaryText.color,
                        isActive: showAll16Colors,
                        hoverBg: hudHoverBg,
                        key: "色板"
                    )
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
                .accessibilityLabel("摘录色板")
                .help(showAll16Colors ? "收起摘录色板" : "展开全部 16 色摘录色板")
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 32)

            Rectangle()
                .fill(hudDiv)
                .frame(height: MarginTokens.Stroke.hairline)

            // Document selections have their own actions and never target a mind-map card.
            HStack(spacing: 0) {
            if store.isDocumentReaderVisible {
                documentActionItems(slotWidth: slotWidth, hudText: hudText, hudHoverBg: hudHoverBg)
            } else {
            // 1. 摘录 / 加入脑图
            hudVectorActionButton(
                "摘录",
                glyph: .autoAddMindMap,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "摘录并加入脑图卡片 (⌘E)"
            ) {
                if let existing = matchingExistingExcerpt {
                    if let nodeID = existing.linkedNodeID {
                        store.jumpToMindMapNode(nodeID)
                        onDismiss()
                    } else if let ss = store.activeStudySet {
                        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "摘录加入脑图")
                        var updatedEx = existing
                        let anchorNode = store.focusedNodeID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
                            ?? store.activeChildMindMapOwnerID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
                            ?? store.nodes.first(where: { $0.parentID == nil })
                        let insertAsChild = ss.autoInsertAsChild
                        let parentID: String? = insertAsChild ? anchorNode?.id : (anchorNode?.parentID ?? anchorNode?.id)
                        let parentObj = parentID.flatMap { pid in store.nodes.first(where: { $0.id == pid }) }
                        let resolvedOwner = parentObj.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? store.activeChildMindMapOwnerID
                        let siblings = store.nodes.filter { $0.parentID == parentID && $0.childMindMapOwnerID == resolvedOwner }
                        let basePosX = (anchorNode?.x ?? 80) + (insertAsChild ? 290 : 0)
                        let basePosY = (siblings.last?.y ?? (anchorNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 118)
                        let title = String((existing.ocrText ?? existing.text).prefix(26))
                        let node = MindMapNode(
                            studySetID: ss.id,
                            parentID: parentID,
                            childMindMapOwnerID: resolvedOwner,
                            title: title.isEmpty ? "摘录 · P.\(existing.pageIndex + 1)" : title,
                            bodyText: existing.ocrText ?? existing.text,
                            excerptID: existing.id,
                            documentID: existing.documentID,
                            pageIndex: existing.pageIndex,
                            highlightRect: existing.rects.first,
                            imagePath: existing.imagePath,
                            tags: existing.tags,
                            colorIndex: existing.colorIndex,
                            x: basePosX,
                            y: basePosY,
                            sortOrder: siblings.count
                        )
                        updatedEx.linkedNodeID = node.id
                        let didSave = (try? store.database.inTransaction { () throws -> Bool in
                            if let pid = parentID, var pNode = store.database.getNode(id: pid), pNode.isCollapsed {
                                pNode.isCollapsed = false
                                pNode.updatedAt = Date()
                                try store.database.upsertNode(pNode)
                            }
                            try store.database.upsertExcerpt(updatedEx)
                            try store.database.upsertNode(node)
                            return true
                        }) ?? false
                        guard didSave else { return }
                        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
                        store.reloadActiveStudySetContents(for: ss)
                        store.focusedNodeID = node.id
                        store.selectedNodeIDs = [node.id]
                        store.layoutRefreshTrigger = UUID()
                        store.showToast("已加入脑图")
                        onDismiss()
                    }
                } else if let onExplicitAddToMindMap {
                    onExplicitAddToMindMap(store.activeColorIndex)
                } else {
                    onCreateExcerpt(store.activeColorIndex, false)
                }
            }

            // 2. 合并（恒定保留槽位：无焦点卡片时合并入最近卡片或自动新建脑图卡片）
            hudVectorActionButton(
                "合并",
                glyph: .mergeIntoCard,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: focusedTargetNode.map { "合并到卡片：\($0.title)" } ?? "合并入脑图卡片（尚无卡片时自动新建）"
            ) {
                let clean = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !documentID.isEmpty, let targetNode = focusedTargetNode else {
                    if let onExplicitAddToMindMap {
                        onExplicitAddToMindMap(store.activeColorIndex)
                    } else {
                        onCreateExcerpt(store.activeColorIndex, false)
                    }
                    return
                }
                let sel = PendingReaderSelection(
                    sourceKind: .textSelection,
                    documentID: documentID,
                    pageIndex: pageIndex,
                    selectedText: clean,
                    overlayAnchorRect: anchorRect
                )
                if store.focusedNodeID == nil { store.focusedNodeID = targetNode.id }
                ReaderAnnotationSessionController.shared.mergeSelectionIntoFocusedNode(
                    selection: sel,
                    colorIndex: store.activeColorIndex,
                    store: store
                )
                onDismiss()
            }

            // 3. 评论
            hudVectorActionButton(
                "评论",
                glyph: .commentBubble,
                slotWidth: slotWidth,
                tint: hudText,
                isActive: showCommentComposer,
                hoverBg: hudHoverBg,
                help: "添加批注评论并摘录"
            ) {
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                    showCommentComposer.toggle()
                    if showCommentComposer {
                        showAll16Colors = false
                        showOCRPreview = false
                    }
                }
            }

            // 4. 设为标题
            hudVectorActionButton(
                "设标题",
                glyph: .setAsTitle,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "设为焦点卡片标题或新建标题卡片"
            ) {
                let clean = selectedText
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                if let targetNode = focusedTargetNode {
                    MarginUndoManager.shared.recordSnapshot(in: store, actionName: "设为卡片标题")
                    var updated = targetNode
                    updated.title = String(clean.prefix(96))
                    store.updateNode(updated)
                    store.showToast("已设为卡片标题")
                    onDismiss()
                } else {
                    onCreateExcerpt(store.activeColorIndex, false)
                }
            }

            // 5. 填空 Cloze
            Button {
                onCreateExcerpt(store.activeColorIndex, true)
            } label: {
                hudIconSlot(
                    MarginMN4Icon(.excerptClozeBracket, size: 16.5, lineWidth: 1.50),
                    slotWidth: slotWidth,
                    tint: hudText,
                    hoverBg: hudHoverBg,
                    key: "填空"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("填空")
            .help("挖空摘录生成闪卡 (Cloze)")

            // 6. 离线 OCR
            hudVectorActionButton(
                "离线OCR",
                glyph: .visionOCR,
                slotWidth: slotWidth,
                tint: hudText,
                isActive: showOCRPreview,
                hoverBg: hudHoverBg,
                help: "离线文本提取与校对摘录 (⇧⌘O)"
            ) {
                if editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    editableOCRText = selectedText
                }
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                    showOCRPreview.toggle()
                    if showOCRPreview {
                        showAll16Colors = false
                        showCommentComposer = false
                    }
                }
            }

            // 7. 复制
            hudVectorActionButton(
                "复制",
                glyph: .copyClip,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "复制选中文本 (⌘C)"
            ) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(selectedText, forType: .string)
                store.showToast("已复制文本")
                onDismiss()
            }

            hudSeparator(hudDiv)

            // 8. 删除（命中既有摘录时删除摘录，否则清除当前选区；仅 Hover 态显示危险红）
            Button {
                if let existing = matchingExistingExcerpt {
                    deleteExistingExcerpt(existing)
                } else {
                    ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
                    onDismiss()
                }
            } label: {
                let isDangerHover = (hoveredActionKey == "删除")
                MarginMN4Icon(.libraryTrash, size: 16.5, lineWidth: 1.50)
                    .foregroundStyle(isDangerHover ? store.palette.statusDanger.color : hudText)
                    .frame(width: slotWidth, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(isDangerHover ? store.palette.statusDanger.opacity(0.20) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mn4ReaderPointingHand()
            .onHover { inside in
                hoveredActionKey = inside ? "删除" : (hoveredActionKey == "删除" ? nil : hoveredActionKey)
            }
            .accessibilityLabel(matchingExistingExcerpt != nil ? "删除此条摘录高亮" : "清除选区")
            .help(matchingExistingExcerpt != nil ? "删除此条摘录高亮" : "清除选区 (Esc)")
            }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 34)
        }
        .frame(height: Self.qbTwoTierHeight)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func documentActionItems(slotWidth: CGFloat, hudText: Color, hudHoverBg: Color) -> some View {
        hudVectorActionButton(
            "高亮",
            glyph: .highlighter,
            slotWidth: slotWidth,
            tint: hudText,
            hoverBg: hudHoverBg,
            help: "保存文档高亮"
        ) {
            applyColorOrCreateExcerpt(colorIdx: store.activeColorIndex)
        }

        hudVectorActionButton(
            "批注",
            glyph: .commentBubble,
            slotWidth: slotWidth,
            tint: hudText,
            isActive: showCommentComposer,
            hoverBg: hudHoverBg,
            help: "为选中文本添加文档批注"
        ) {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                showCommentComposer.toggle()
                if showCommentComposer {
                    showAll16Colors = false
                    showOCRPreview = false
                }
            }
        }

        hudVectorActionButton(
            "复制",
            glyph: .copyClip,
            slotWidth: slotWidth,
            tint: hudText,
            hoverBg: hudHoverBg,
            help: "复制选中文本 (⌘C)"
        ) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(selectedText, forType: .string)
            store.showToast("已复制文本")
            onDismiss()
        }

        if ReaderTranslationSupport.isAvailable {
            Button {
                isTranslationPresented = true
            } label: {
                hudIconSlot(
                    Text("译").font(.system(size: 15, weight: .medium)),
                    slotWidth: slotWidth,
                    tint: hudText,
                    hoverBg: hudHoverBg,
                    key: "翻译"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("翻译选中文本")
            .help("使用 macOS 翻译")
            .readerTranslationPresentation(isPresented: $isTranslationPresented, text: selectedText)
        }

        Button {
            let started = ReaderSpeechSynthesizerBridge.shared.toggleSpeak(selectedText)
            store.showToast(started ? "开始离线朗读" : "已停止朗读")
        } label: {
            hudIconSlot(
                Image(systemName: "speaker.wave.2")
                    .font(.system(size: 14, weight: .medium)),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "朗读"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("朗读选中文本")
        .help("离线语音朗读选中文本")

        Button {
            lookupSelectedText()
        } label: {
            hudIconSlot(
                MarginMN4Icon(.libraryGuide, size: 16.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "查词"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查词")
        .help("使用 macOS 系统词典查询选中文本")

        Button {
            let query = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return }
            store.omniSearchQuery = query
            store.isOmniSearchPresented = true
            onDismiss()
        } label: {
            hudIconSlot(
                MarginMN4Icon(.search, size: 16.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "搜索"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("搜索选中文本")
        .help("在文档库中搜索选中文本")

        if let existing = matchingExistingExcerpt {
            Button {
                deleteExistingExcerpt(existing)
            } label: {
                hudIconSlot(
                    MarginMN4Icon(.libraryTrash, size: 16.5, lineWidth: 1.50),
                    slotWidth: slotWidth,
                    tint: hoveredActionKey == "删除高亮" ? store.palette.statusDanger.color : hudText,
                    hoverBg: hudHoverBg,
                    key: "删除高亮"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除此条文档高亮")
            .help("删除此条文档高亮")
        }

        Button(action: onDismiss) {
            hudIconSlot(
                MarginMN4Icon(.closeCross, size: 14.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "清除选区"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除选区")
        .help("清除选区 (Esc)")
    }

    private func lookupSelectedText() {
        let clean = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let contentView = window.contentView else { return }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let anchor = contentView.convert(windowPoint, from: nil)
        contentView.showDefinition(for: NSAttributedString(string: clean), at: anchor)
        onDismiss()
    }

    private func hudSeparator(_ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: MarginTokens.Stroke.hairline, height: 18)
            .padding(.horizontal, 3)
    }

    private func hudIconSlot<IconContent: View>(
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
                    .fill((isActive || hoveredActionKey == key) ? hoverBg : Color.clear)
            )
            .contentShape(Rectangle())
            .mn4ReaderPointingHand()
            .onHover { inside in
                hoveredActionKey = inside ? key : (hoveredActionKey == key ? nil : hoveredActionKey)
            }
    }

    private func hudVectorActionButton(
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
            hudIconSlot(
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

    private func commitEditedOCRPreview() {
        let trimmed = editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !documentID.isEmpty else {
            onCreateExcerpt(store.activeColorIndex, false)
            return
        }
        let sel = PendingReaderSelection(
            sourceKind: .ocrSelection,
            documentID: documentID,
            pageIndex: pageIndex,
            selectedText: trimmed,
            ocrText: trimmed,
            overlayAnchorRect: anchorRect
        )
        _ = ReaderAnnotationSessionController.shared.commitSelectionAsExcerpt(
            selection: sel,
            colorIndex: store.activeColorIndex,
            autoAddNode: !store.isDocumentReaderVisible,
            insertAsChild: !store.isDocumentReaderVisible && (store.activeStudySet?.autoInsertAsChild ?? true),
            store: store
        )
        showOCRPreview = false
        onDismiss()
    }

    private func applyColorOrCreateExcerpt(colorIdx: Int) {
        if let existing = matchingExistingExcerpt {
            guard ReaderAnnotationSessionController.shared.updateExcerptColor(
                id: existing.id,
                colorIndex: colorIdx,
                store: store
            ) else { return }
            showAll16Colors = false
            onDismiss()
        } else {
            store.activeColorIndex = colorIdx
            showAll16Colors = false
            onCreateExcerpt(colorIdx, false)
        }
    }

    private func commitCommentAction() {
        let trimmed = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, store.readerAnnotationStudySetID != nil else { return }
        if let existing = matchingExistingExcerpt {
            guard ReaderExcerptCommentPersistence.append(trimmed, to: existing, store: store) else { return }
        } else if let saveComment = onSaveComment {
            guard saveComment(store.activeColorIndex, trimmed) else { return }
        } else if let customWithComment = onCreateExcerptWithComment {
            customWithComment(store.activeColorIndex, trimmed)
            guard let saved = matchingExistingExcerpt else { return }
            if saved.commentText?.contains(trimmed) != true {
                guard ReaderExcerptCommentPersistence.append(trimmed, to: saved, store: store) else { return }
            }
        } else {
            let cleanText = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !documentID.isEmpty, !cleanText.isEmpty else { return }
            let (excerpt, _) = store.createExcerpt(
                documentID: documentID,
                pageIndex: pageIndex,
                kind: .text,
                text: cleanText,
                colorIndex: store.activeColorIndex,
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            )
            guard ReaderExcerptCommentPersistence.append(trimmed, to: excerpt, store: store) else { return }
        }
        draftComment = ""
        showCommentComposer = false
        onDismiss()
    }

    private func deleteExistingExcerpt(_ ex: Excerpt) {
        ReaderAnnotationSessionController.shared.deleteExcerpt(id: ex.id, store: store)
        if store.database.getExcerpt(id: ex.id) == nil {
            onDismiss()
        }
    }
}
