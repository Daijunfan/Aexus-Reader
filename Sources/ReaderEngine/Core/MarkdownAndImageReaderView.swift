import SwiftUI
import AppKit
import Combine
import Vision
import ImageIO
import MarginCore

// MARK: - Native High-DPI Markdown & Image Document Readers (`MarkdownAndImageReaderView`)

public struct MarkdownAndImageReaderView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public let document: MarginDocument
    public var searchQuery: String
    public var onTOCLoaded: (([TOCItem]) -> Void)?

    public init(
        store: MarginWorkspaceStore,
        document: MarginDocument,
        searchQuery: String = "",
        onTOCLoaded: (([TOCItem]) -> Void)? = nil
    ) {
        self.store = store
        self.document = document
        self.searchQuery = searchQuery
        self.onTOCLoaded = onTOCLoaded
    }

    public var body: some View {
        switch document.format {
        case .markdown:
            NativeMarkdownReaderView(
                store: store,
                document: document,
                searchQuery: searchQuery,
                onTOCLoaded: onTOCLoaded
            )
        case .image:
            NativeImageDocumentReaderView(
                store: store,
                document: document
            )
        default:
            NativeMarkdownReaderView(
                store: store,
                document: document,
                searchQuery: searchQuery,
                onTOCLoaded: onTOCLoaded
            )
        }
    }
}

/// The main-file revision is published only with successfully decoded content.
/// Attachment revisions are sampled before rendering and advance with a forced
/// content revision, so a dependency probe can never silently bless old bitmaps.
private struct NativeReaderLoadedSource: Equatable, Sendable {
    let documentID: String
    let filePath: String
    let revision: ReaderDocumentSourceRevision
    let attachments: [String: ReaderDocumentSourceRevision]
}

private struct NativeMarkdownImageReference: Sendable {
    let altText: String
    let url: URL
}

private enum NativeReaderSourceProbe {
    /// One sequential metadata worker, yielding between small batches. No image
    /// decoding, whole-file hashing, per-frame I/O, or permanently running watcher.
    static func attachmentRevisions(
        for paths: [String]
    ) async throws -> [String: ReaderDocumentSourceRevision] {
        var revisions: [String: ReaderDocumentSourceRevision] = [:]
        revisions.reserveCapacity(paths.count)
        for (index, path) in paths.enumerated() {
            try Task.checkCancellation()
            revisions[path] = ReaderDocumentSourceRevision.read(filePath: path)
            if index % 32 == 31 { await Task.yield() }
        }
        try Task.checkCancellation()
        return revisions
    }

    static func refresh(_ loaded: NativeReaderLoadedSource) async throws -> NativeReaderLoadedSource {
        try Task.checkCancellation()
        let attachments = try await attachmentRevisions(for: loaded.attachments.keys.sorted())
        try Task.checkCancellation()
        return NativeReaderLoadedSource(
            documentID: loaded.documentID,
            filePath: loaded.filePath,
            revision: ReaderDocumentSourceRevision.read(filePath: loaded.filePath),
            attachments: attachments
        )
    }
}

/// Probe the identity that actually produced the mounted content. Never seed a
/// "loaded" baseline from an unrelated first stat that may finish after decoding.
@MainActor
private struct NativeReaderSourceRefreshModifier: ViewModifier {
    let documentID: String
    let filePath: String
    let isFocusedDocument: Bool
    let metadataUpdates: AnyPublisher<Void, Never>
    @Binding var isLoading: Bool
    @Binding var loadedSource: NativeReaderLoadedSource?
    @Binding var reloadToken: UUID
    var onAttachmentChange: () -> Void = {}
    @State private var pendingExternalRefresh = false
    @State private var revisionTask: Task<Void, Never>?
    @State private var requestID = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { checkSourceRevision(allowFailedLoadRetry: !isLoading) }
            .onChange(of: documentID) { _, _ in
                pendingExternalRefresh = false
                checkSourceRevision()
            }
            .onChange(of: filePath) { _, _ in
                pendingExternalRefresh = false
                checkSourceRevision()
            }
            .onChange(of: loadedSource) { _, _ in checkSourceRevision() }
            .onChange(of: isLoading) { _, loading in
                if loading {
                    revisionTask?.cancel()
                    revisionTask = nil
                    requestID = UUID()
                } else {
                    let shouldRetry = pendingExternalRefresh
                    pendingExternalRefresh = false
                    checkSourceRevision(allowFailedLoadRetry: shouldRetry)
                }
            }
            .onChange(of: isFocusedDocument) { _, focused in
                if focused { checkSourceRevision(allowFailedLoadRetry: true) }
            }
            .onReceive(metadataUpdates) { _ in
                checkSourceRevision(allowFailedLoadRetry: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                checkSourceRevision(allowFailedLoadRetry: true)
            }
            .onDisappear {
                revisionTask?.cancel()
                revisionTask = nil
                pendingExternalRefresh = false
                requestID = UUID()
            }
    }

    private func requestReload() {
        guard !isLoading else { return }
        // Lock the request before SwiftUI starts the new task generation.
        isLoading = true
        reloadToken = UUID()
    }

    private func checkSourceRevision(allowFailedLoadRetry: Bool = false) {
        revisionTask?.cancel()
        revisionTask = nil
        let token = UUID()
        requestID = token
        guard !isLoading else {
            if allowFailedLoadRetry { pendingExternalRefresh = true }
            return
        }
        guard let baseline = loadedSource, baseline.documentID == documentID,
              baseline.filePath == filePath else {
            // Consume at most one external event after a failed load. A failure
            // itself does not enqueue another retry.
            if loadedSource == nil, allowFailedLoadRetry { requestReload() }
            return
        }
        revisionTask = Task { @MainActor in
            defer {
                if requestID == token { revisionTask = nil }
            }
            do {
                // Coalesce metadata publications and focus/activation bursts.
                try await Task.sleep(for: .milliseconds(80))
                try Task.checkCancellation()
                let reader = Task.detached(priority: .utility) {
                    try await NativeReaderSourceProbe.refresh(baseline)
                }
                let observed = try await withTaskCancellationHandler {
                    try await reader.value
                } onCancel: {
                    reader.cancel()
                }
                guard !Task.isCancelled, requestID == token, !isLoading,
                      loadedSource == baseline else { return }
                if observed.revision != baseline.revision {
                    requestReload()
                } else if observed.attachments != baseline.attachments {
                    // Advance both observed dependencies and the mounted content
                    // key together. This does not reindex unchanged main text.
                    loadedSource = observed
                    onAttachmentChange()
                }
            } catch {
                // Cancellation supersedes this probe; a later event can retry.
            }
        }
    }
}

// MARK: - 1. Native Structured Markdown Reader (Headings + Tables + LaTeX Math + Code + Quotes + Lists + Images + Extend Margin)

public struct NativeMarkdownReaderView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public let document: MarginDocument
    public var searchQuery: String
    public var onTOCLoaded: (([TOCItem]) -> Void)?

    @State private var rawMarkdown: String = ""
    @State private var sourceRevision = UUID()
    @State private var sourceReloadToken = UUID()
    @State private var loadedSource: NativeReaderLoadedSource?
    @State private var sourceLoadRequestID = UUID()
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var indexingTask: Task<Void, Never>?
    @State private var selectedSnippet: String = ""
    @State private var selectedExistingExcerptID: String? = nil
    @State private var selectedUTF16Range: NSRange? = nil
    @State private var selectionAnchorRect: CGRect = .zero
    @State private var activePulseID: UUID? = nil
    @State private var resolvedPulseRect: CGRect? = nil
    @State private var scrollTargetSubstring: String = ""
    @State private var scrollTargetTrigger: UUID = UUID()
    @State private var viewportStartScrollTrigger: UUID?
    @State private var clearSelectionToken: UUID = UUID()
    @State private var isMarginExtendEnabled: Bool = false

    public init(
        store: MarginWorkspaceStore,
        document: MarginDocument,
        searchQuery: String = "",
        onTOCLoaded: (([TOCItem]) -> Void)? = nil
    ) {
        self.store = store
        self.document = document
        self.searchQuery = searchQuery
        self.onTOCLoaded = onTOCLoaded
    }

    private var treatsAsPlainText: Bool {
        URL(fileURLWithPath: document.filePath).pathExtension.lowercased() == "txt"
    }

    public var body: some View {
        let palette = store.palette
        let paperBg = PDFThemeFilterPipeline.paperBackgroundRGBA(for: store.theme)
        let docExcerpts = store.excerpts.filter { $0.documentID == document.id }
        let baseDirURL = URL(fileURLWithPath: document.filePath).deletingLastPathComponent()

        GeometryReader { viewportGeo in
            let maximumImageWidth = markdownImageWidth(in: viewportGeo.size.width)
            let mdCacheKey = "\(document.id)|source:\(sourceRevision)|plain:\(treatsAsPlainText)|imageWidth:\(Int(maximumImageWidth))|t:\(store.theme.rawValue)|img:\(store.darkModePreserveImageColors)|z:\(Int((store.readerZoomScale * 100).rounded()))|q:\(searchQuery)|r:\(store.recallMaskEnabled)|annotations:\(store.readerShowsAnnotations)|rev:\(store.contentMutationRevision)|ex:\(docExcerpts.count)"
            let cachedMarkdownAttr = RichTextRenderCache.shared.getOrBuild(key: mdCacheKey) {
                let sourceVer = NativeReaderSourceVersion(url: URL(fileURLWithPath: document.filePath))
                var anchoredRanges: [String: NSRange] = [:]
                for ex in docExcerpts {
                    if let anchor = EPUBExcerptTextAnchor.load(excerptID: ex.id, database: store.database),
                       anchor.matches(sectionIndex: 0, version: sourceVer) {
                        anchoredRanges[ex.id] = anchor.range
                    }
                }
                return Self.renderMarkdownAttributedString(
                    markdown: rawMarkdown,
                    excerpts: store.readerShowsAnnotations ? docExcerpts : [],
                    palette: palette,
                    zoomScale: store.readerZoomScale,
                    searchQuery: searchQuery,
                    recallMaskEnabled: store.recallMaskEnabled,
                    baseDirectoryURL: baseDirURL,
                    theme: store.theme,
                    preserveImageColors: store.darkModePreserveImageColors,
                    isPlainText: treatsAsPlainText,
                    maximumImageWidth: maximumImageWidth,
                    anchoredRanges: anchoredRanges
                )
            }
            ZStack(alignment: .topLeading) {
                palette.readerBackdrop.color

                HStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        NativeRichTextSelectableSheet(
                            attributedContent: cachedMarkdownAttr,
                            contentCacheKey: mdCacheKey,
                            paperColor: paperBg.nsColor,
                            backdropColor: palette.readerBackdrop.nsColor,
                            paperBorderColor: palette.divider.nsColor,
                            horizontalInset: document.smartCropEnabled ? 26 : 54,
                            verticalInset: document.smartCropEnabled ? 24 : 42,
                            bottomReadingInset: store.readerShowsProgress && !store.isReaderImmersive ? 16 : 0,
                            preferredMaxPaperWidth: CGFloat(820.0 * max(0.80, min(1.85, store.readerZoomScale))),
                            isSmartCropped: document.smartCropEnabled,
                            documentID: document.id,
                            pageIndex: 0,
                            readerToolMode: store.readerToolMode,
                            readerDisplayMode: store.readerDisplayMode,
                            readerBrightness: store.readerBrightness,
                            sectionIdentity: document.id,
                            clearSelectionToken: clearSelectionToken,
                            scrollToSubstring: scrollTargetSubstring,
                            scrollTrigger: scrollTargetTrigger,
                            scrollToStartTrigger: viewportStartScrollTrigger,
                            onOpenLink: { href, _ in openMarkdownLink(href) },
                            onSelectionRangeChanged: { range in selectedUTF16Range = range },
                            onSelectionChanged: { text, anchor in
                                selectedSnippet = text
                                selectionAnchorRect = anchor
                                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    selectedExistingExcerptID = nil
                                }
                            },
                            onClickedExistingExcerptID: { exID in
                                selectedExistingExcerptID = exID
                                // Single source of truth: FloatingTextExcerptBar handles Markdown excerpts;
                                // never also populate pendingSelection (which would mount a second competing bar).
                                if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                                    ReaderAnnotationSessionController.shared.pendingSelection = nil
                                }
                                if let ex = store.excerpts.first(where: { $0.id == exID }) {
                                    if !store.isDocumentReaderVisible, let nodeID = ex.linkedNodeID {
                                        _ = store.focusLinkedMindMapNodeGently(nodeID)
                                    }
                                }
                            },
                            onClearSelectionState: {
                                selectedSnippet = ""
                                selectedExistingExcerptID = nil
                                selectionAnchorRect = .zero
                            },
                            onResolvedPulseRectInSheet: { rect, triggerID in
                                guard triggerID == scrollTargetTrigger else { return }
                                resolvedPulseRect = rect
                                activePulseID = triggerID
                            }
                        )

                        if let makeOverlay = ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay {
                            makeOverlay(store, document, nil)
                        }

                        if let pulse = activePulseID {
                            GeometryReader { geo in
                                let target = resolvedPulseRect ?? CGRect(
                                    x: max(40, geo.size.width * 0.12),
                                    y: max(48, geo.size.height * 0.22),
                                    width: max(180, geo.size.width * 0.76),
                                    height: 54
                                )
                                PDFPulseHighlighter(
                                    targetRect: target,
                                    colorIndex: store.activeColorIndex,
                                    pageLabel: document.title,
                                    triggerID: pulse
                                )
                            }
                        }

                        // Margin expansion ("页边留白") is toggled from the excerpt bar / toolbar,
                        // keeping the top-right document canvas unobstructed.
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if isMarginExtendEnabled {
                        ReaderMarginExtendGutterView(
                            store: store,
                            documentID: document.id,
                            pageIndex: 0,
                            paperColor: paperBg.color,
                            excerpts: docExcerpts,
                            sectionLabel: document.title
                        )
                        .frame(width: min(228, max(168, viewportGeo.size.width * 0.28)))
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }

                let hasValidSelectedExcerpt = selectedExistingExcerptID.map { id in
                    store.excerpts.contains(where: { $0.id == id })
                } ?? true
                if store.readerToolMode == .selectText,
                   hasValidSelectedExcerpt,
                   !selectedSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    FloatingTextExcerptBar(
                        store: store,
                        documentID: document.id,
                        pageIndex: 0,
                        selectedText: selectedSnippet,
                        explicitExistingExcerptID: selectedExistingExcerptID,
                        anchorRect: selectionAnchorRect,
                        containerSize: viewportGeo.size,
                        onCreateExcerpt: { colorIdx, asCloze in
                            _ = commitMarkdownExcerpt(colorIdx: colorIdx, asCloze: asCloze, initialComment: nil)
                        },
                        onExplicitAddToMindMap: { colorIdx in
                            _ = commitMarkdownExcerpt(colorIdx: colorIdx, asCloze: false, initialComment: nil, forceAutoAddNode: true)
                        },
                        onDismiss: {
                            selectedSnippet = ""
                            selectedExistingExcerptID = nil
                            selectionAnchorRect = .zero
                            clearSelectionToken = UUID()
                            if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                                ReaderAnnotationSessionController.shared.pendingSelection = nil
                            }
                        },
                        onSaveComment: { colorIdx, commentText in
                            commitMarkdownExcerpt(colorIdx: colorIdx, asCloze: false, initialComment: commentText)
                        }
                    )
                }
            }
        }
        .allowsHitTesting(!isLoading && loadError == nil)
        .onReceive(ReaderAnnotationSessionController.shared.$marginExpansionsByDocument) { expansions in
            let expansion = expansions[document.id] ?? .none
            guard isMarginExtendEnabled != expansion.isActive else { return }
            selectedSnippet = ""
            selectedExistingExcerptID = nil
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
            if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
            }
            isMarginExtendEnabled = expansion.isActive
        }
        .onChange(of: store.readerToolMode) { _, mode in
            if mode != .selectText {
                selectedSnippet = ""
                selectedExistingExcerptID = nil
                selectionAnchorRect = .zero
                clearSelectionToken = UUID()
            }
        }
        .onChange(of: store.isReaderImmersive) { _, _ in
            selectedSnippet = ""
            selectedExistingExcerptID = nil
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
        }
        .onChange(of: store.contentMutationRevision) { _, _ in
            if let exID = selectedExistingExcerptID,
               !store.excerpts.contains(where: { $0.id == exID }) {
                selectedSnippet = ""
                selectedExistingExcerptID = nil
                selectionAnchorRect = .zero
                clearSelectionToken = UUID()
            }
        }
        .overlay {
            if isLoading {
                ProgressView("正在读取文档…")
                    .padding(20)
                    .background(palette.readerBackdrop.color, in: RoundedRectangle(cornerRadius: 10))
            } else if let loadError {
                Text(loadError)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.secondaryText.color)
                    .multilineTextAlignment(.center)
                    .padding(24)
            }
        }
        .modifier(NativeReaderSourceRefreshModifier(
            documentID: document.id,
            filePath: document.filePath,
            isFocusedDocument: store.activeDocument?.id == document.id,
            metadataUpdates: store.libraryMetadataUpdates,
            isLoading: $isLoading,
            loadedSource: $loadedSource,
            reloadToken: $sourceReloadToken,
            onAttachmentChange: { sourceRevision = UUID() }
        ))
        .task(id: "\(document.id)|\(document.filePath)|\(document.fileSize)|reload:\(sourceReloadToken)") {
            selectedSnippet = ""
            selectionAnchorRect = .zero
            clearSelectionToken = UUID()
            resolvedPulseRect = nil
            activePulseID = nil
            await loadMarkdown()
            guard !Task.isCancelled else { return }
            if let jump = store.latestPulseJump,
               jump.documentID == document.id,
               abs(jump.timestamp.timeIntervalSinceNow) < 5.0 {
                applyMarkdownPulseJump(jump)
            }
        }
        .onDisappear {
            sourceLoadRequestID = UUID()
            indexingTask?.cancel()
            indexingTask = nil
        }
        .onChange(of: store.latestPulseJump) { _, jump in
            guard let jump, jump.documentID == document.id else { return }
            applyMarkdownPulseJump(jump)
        }
    }

    private func openMarkdownLink(_ href: String) -> Bool {
        guard !treatsAsPlainText else { return false }
        let sourceURL = URL(fileURLWithPath: document.filePath).standardizedFileURL
        guard let destination = URL(string: href, relativeTo: sourceURL)?.absoluteURL,
              destination.isFileURL,
              destination.standardizedFileURL.path == sourceURL.path else { return false }
        let fragment = URLComponents(url: destination, resolvingAgainstBaseURL: true)?.fragment ?? ""
        selectedSnippet = ""
        selectionAnchorRect = .zero
        clearSelectionToken = UUID()
        if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == document.id {
            ReaderAnnotationSessionController.shared.pendingSelection = nil
        }
        if fragment.isEmpty {
            scrollTargetSubstring = ""
            viewportStartScrollTrigger = UUID()
            return true
        }

        let headings = Self.extractMarkdownTOC(from: rawMarkdown)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        for heading in headings {
            let slug = heading.title.lowercased().unicodeScalars.compactMap { scalar -> String? in
                if CharacterSet.whitespacesAndNewlines.contains(scalar) { return "-" }
                return allowed.contains(scalar) ? String(scalar) : nil
            }.joined()
            guard fragment.lowercased() == slug
                    || fragment.compare(heading.title, options: .caseInsensitive) == .orderedSame else { continue }
            resolvedPulseRect = nil
            activePulseID = nil
            scrollTargetSubstring = heading.title
            scrollTargetTrigger = UUID()
            return true
        }
        store.showToast("未找到文档中的对应标题")
        return true
    }

    private func markdownImageWidth(in viewportWidth: CGFloat) -> CGFloat {
        // Match NativeReaderTextView's paper/inset model. Reserve the legacy
        // scroller and text-container line padding before fitting attachments.
        guard !treatsAsPlainText, rawMarkdown.contains("![") else { return 520 }
        let gutter = isMarginExtendEnabled ? min(228, max(168, viewportWidth * 0.28)) : 0
        let paneWidth = max(1, viewportWidth - gutter - 16)
        let inset: CGFloat = document.smartCropEnabled ? 26 : 54
        let preferredWidth = CGFloat(820.0 * max(0.80, min(1.85, store.readerZoomScale)))
        let paperWidth: CGFloat
        if document.smartCropEnabled || paneWidth <= 420 {
            paperWidth = paneWidth
        } else {
            let backdropInset: CGFloat = paneWidth >= 640 ? 18 : 10
            paperWidth = min(max(360, paneWidth - backdropInset * 2), max(500, preferredWidth))
        }
        let availableWidth = max(1, paperWidth - inset * 2 - 10)
        // Bucketing avoids rebuilding attachments for every fractional resize.
        return max(1, floor(availableWidth / 8) * 8)
    }

    @discardableResult
    private func commitMarkdownExcerpt(colorIdx: Int, asCloze: Bool, initialComment: String?, forceAutoAddNode: Bool = false) -> Bool {
        let clean = selectedSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, store.readerAnnotationStudySetID != nil else { return false }
        let spans: [ClozeSpan] = asCloze && !store.isDocumentReaderVisible
            ? [ClozeSpan(clozeIndex: 1, location: 0, length: (clean as NSString).length, answerText: clean)]
            : []
        let resolvedAutoAdd: Bool? = store.isDocumentReaderVisible ? false : (forceAutoAddNode ? true : nil)
        let (excerpt, _) = store.createExcerpt(
            documentID: document.id,
            pageIndex: 0,
            kind: .text,
            text: clean,
            rects: [],
            colorIndex: colorIdx,
            clozeSpans: spans,
            autoAddNode: resolvedAutoAdd
        )
        guard store.database.getExcerpt(id: excerpt.id) != nil else { return false }
        if let selection = selectedUTF16Range,
           let version = NativeReaderSourceVersion(url: URL(fileURLWithPath: document.filePath)),
           let anchor = EPUBExcerptTextAnchor.capture(selection: selection, selectedText: selectedSnippet, sectionIndex: 0, version: version) {
            anchor.save(excerptID: excerpt.id, database: store.database)
        }
        if let comment = initialComment?.trimmingCharacters(in: .whitespacesAndNewlines),
           !comment.isEmpty {
            guard ReaderExcerptCommentPersistence.append(comment, to: excerpt, store: store) else { return false }
        }
        selectedSnippet = ""
        selectedExistingExcerptID = nil
        selectionAnchorRect = .zero
        clearSelectionToken = UUID()
        return true
    }

    private func applyMarkdownPulseJump(_ jump: PulseJumpRequest) {
        resolvedPulseRect = nil
        activePulseID = jump.id
        if let exID = jump.excerptID, let ex = store.excerpts.first(where: { $0.id == exID }), !ex.text.isEmpty {
            scrollTargetSubstring = ex.text
            scrollTargetTrigger = jump.id
        } else if let kw = jump.searchKeyword, !kw.isEmpty {
            scrollTargetSubstring = kw
            scrollTargetTrigger = jump.id
        } else {
            scrollTargetSubstring = ""
            scrollTargetTrigger = jump.id
        }
    }

    @MainActor
    private func loadMarkdown() async {
        let loadID = UUID()
        sourceLoadRequestID = loadID
        indexingTask?.cancel()
        indexingTask = nil
        isLoading = true
        loadedSource = nil
        loadError = nil
        rawMarkdown = ""
        sourceRevision = UUID()
        let url = URL(fileURLWithPath: document.filePath)
        let sourcePath = document.filePath
        let docID = document.id
        let isPlainText = treatsAsPlainText
        let db = store.database
        let loader = Task.detached(priority: .userInitiated) { () async throws -> (String, NativeReaderLoadedSource) in
            try Task.checkCancellation()
            let revision = ReaderDocumentSourceRevision.read(filePath: sourcePath)
            let text = try UniversalDocumentConverter.decodeText(at: url)
            try Task.checkCancellation()
            let dependencyPaths = Self.markdownAttachmentDependencyPaths(
                from: text, baseDirectoryURL: url.deletingLastPathComponent(), isPlainText: isPlainText
            )
            let attachments = try await NativeReaderSourceProbe.attachmentRevisions(for: dependencyPaths)
            guard ReaderDocumentSourceRevision.read(filePath: sourcePath) == revision else {
                throw NSError(domain: "NativeMarkdownReader", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "文件在读取期间发生变化，请重新打开文档。"
                ])
            }
            try Task.checkCancellation()
            return (text, NativeReaderLoadedSource(
                documentID: docID, filePath: sourcePath, revision: revision, attachments: attachments
            ))
        }
        do {
            let (text, source) = try await withTaskCancellationHandler {
                try await loader.value
            } onCancel: {
                loader.cancel()
            }
            try Task.checkCancellation()
            guard sourceLoadRequestID == loadID else { return }
            guard ReaderDocumentSourceRevision.read(filePath: sourcePath) == source.revision else {
                throw NSError(domain: "NativeMarkdownReader", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "文件在读取期间发生变化，请重新打开文档。"
                ])
            }
            guard let current = db.getDocument(id: docID), !current.isTrashed,
                  current.filePath == sourcePath else {
                isLoading = false
                return
            }
            let sourceVersion = NativeReaderSourceVersion(revision: source.revision)
            rawMarkdown = text
            loadedSource = source
            sourceRevision = UUID()
            isLoading = false
            onTOCLoaded?(isPlainText ? [] : Self.extractMarkdownTOC(from: text))

            // The native surface is one reflowing page. Its TOC, excerpts, and
            // annotations all use page zero; synthetic character pages disagree
            // with that layout and make the shared progress rail misleading.
            let metadataChanged = (try? db.inTransaction { () throws -> Bool in
                guard var current = db.getDocument(id: docID), !current.isTrashed,
                      current.filePath == sourcePath,
                      NativeReaderSourceVersion(url: url) == sourceVersion else { return false }
                guard current.pageCount != 1 || current.currentPage != 0 else { return false }
                current.pageCount = 1
                current.currentPage = 0
                current.readingProgress = 1
                try db.upsertDocument(current)
                return true
            }) ?? false
            if metadataChanged { store.reloadAll() }

            indexingTask = Task.detached(priority: .utility) {
                do {
                    try db.inTransaction {
                        try Task.checkCancellation()
                        guard let current = db.getDocument(id: docID), !current.isTrashed,
                              current.filePath == sourcePath,
                              NativeReaderSourceVersion(url: url) == sourceVersion else { return }
                        let cached = db.getDocumentPageText(documentID: docID, pageIndex: 0)
                        let retainedOCR = cached?.rawText == text ? (cached?.ocrText ?? "") : ""
                        try db.replaceDocumentPageTexts(
                            documentID: docID,
                            pageTexts: [(pageIndex: 0, rawText: text, ocrText: retainedOCR)]
                        )
                        try Task.checkCancellation()
                        guard NativeReaderSourceVersion(url: url) == sourceVersion else {
                            throw CancellationError()
                        }
                    }
                } catch {
                    // Closing or replacing the document cancels pending indexing.
                }
            }
        } catch {
            guard !Task.isCancelled, sourceLoadRequestID == loadID else { return }
            isLoading = false
            onTOCLoaded?([])
            loadError = "无法读取文档：\(url.lastPathComponent)\n\(error.localizedDescription)"
        }
    }

    public static func extractMarkdownTOC(from markdown: String) -> [TOCItem] {
        DocumentTOCEngine.extractMarkdownHeadings(from: markdown)
    }

    /// These block-marker rules match DocumentTOCEngine.extractMarkdownHeadings.
    nonisolated private static func markdownFenceCandidate(
        _ line: String
    ) -> (marker: Character, length: Int, indentation: Int, suffix: Substring)? {
        let indentation = line.prefix { $0 == " " }.count
        guard indentation <= 3 else { return nil }
        let candidate = line.dropFirst(indentation)
        guard let marker = candidate.first, marker == "`" || marker == "~" else { return nil }
        let length = candidate.prefix { $0 == marker }.count
        guard length >= 3 else { return nil }
        return (marker, length, indentation, candidate.dropFirst(length))
    }

    nonisolated private static func markdownHeading(
        _ line: String
    ) -> (level: Int, title: String)? {
        let indentation = line.prefix { $0 == " " }.count
        guard indentation <= 3 else { return nil }
        let candidate = line.dropFirst(indentation)
        let level = candidate.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        var title = candidate.dropFirst(level)
        guard title.isEmpty || title.first == " " || title.first == "\t" else { return nil }
        while title.first == " " || title.first == "\t" { title = title.dropFirst() }
        while title.last == " " || title.last == "\t" { title = title.dropLast() }
        let closingHashes = title.reversed().prefix { $0 == "#" }.count
        if closingHashes > 0 {
            let prefix = title.dropLast(closingHashes)
            if prefix.isEmpty || prefix.last == " " || prefix.last == "\t" {
                title = prefix
                while title.last == " " || title.last == "\t" { title = title.dropLast() }
            }
        }
        return (level, String(title))
    }

    /// Shared by rendering and worker-side dependency capture. This deliberately
    /// matches the existing whole-line image subset, including its URL semantics.
    nonisolated private static func markdownImageReferences(
        in lines: [String],
        baseDirectoryURL: URL?
    ) -> [Int: NativeMarkdownImageReference] {
        var references: [Int: NativeMarkdownImageReference] = [:]
        var codeFence: (marker: Character, length: Int)?
        var inMathBlock = false
        for (lineIndex, sourceLine) in lines.enumerated() {
            let rawLine = lineIndex == 0 && sourceLine.hasPrefix("\u{FEFF}")
                ? String(sourceLine.dropFirst()) : sourceLine
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let activeFence = codeFence {
                if let closing = markdownFenceCandidate(rawLine),
                   closing.marker == activeFence.marker, closing.length >= activeFence.length,
                   closing.suffix.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    codeFence = nil
                }
                continue
            }
            if !inMathBlock, let opening = markdownFenceCandidate(rawLine),
               opening.marker == "~" || !opening.suffix.contains("`") {
                codeFence = (opening.marker, opening.length)
                continue
            }
            if trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$"), trimmed.count > 4 { continue }
            if trimmed == "$$" {
                inMathBlock.toggle()
                continue
            }
            guard !inMathBlock,
                  trimmed.hasPrefix("!["), trimmed.hasSuffix(")"),
                  let altClose = trimmed.range(of: "](") else { continue }
            let altText = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<altClose.lowerBound])
            let rawPath = String(trimmed[altClose.upperBound..<trimmed.index(before: trimmed.endIndex)])
            let decodedPath = rawPath.removingPercentEncoding ?? rawPath
            // File URLs must be parsed before decoding, preserving literal #, ?,
            // and percent sequences in their filenames.
            let url: URL = if let fileURL = URL(string: rawPath), fileURL.isFileURL {
                fileURL
            } else if decodedPath.hasPrefix("/") {
                URL(fileURLWithPath: decodedPath)
            } else {
                (baseDirectoryURL ?? URL(fileURLWithPath: NSTemporaryDirectory()))
                    .appendingPathComponent(decodedPath)
            }
            references[lineIndex] = NativeMarkdownImageReference(altText: altText, url: url)
        }
        return references
    }

    nonisolated private static func markdownAttachmentDependencyPaths(
        from markdown: String,
        baseDirectoryURL: URL,
        isPlainText: Bool
    ) -> [String] {
        guard !isPlainText, markdown.contains("![") else { return [] }
        let references = markdownImageReferences(
            in: markdown.components(separatedBy: .newlines), baseDirectoryURL: baseDirectoryURL
        )
        // Keep missing/undecodable references, and retain logical symlink paths.
        // Each metadata probe resolves their current targets independently.
        return Array(Set(references.values.map { $0.url.path })).sorted()
    }

    @MainActor
    public static func renderMarkdownAttributedString(
        markdown: String,
        excerpts: [Excerpt],
        palette: MarginThemePalette,
        zoomScale: Double,
        searchQuery: String,
        recallMaskEnabled: Bool,
        baseDirectoryURL: URL? = nil,
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true,
        isPlainText: Bool = false,
        maximumImageWidth: CGFloat? = nil,
        anchoredRanges: [String: NSRange] = [:]
    ) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let baseSize = CGFloat(15.5 * max(0.65, min(2.6, zoomScale)))
        let primary = MarginTokens.readerPaperInk(for: theme).nsColor
        let secondary = palette.secondaryText.nsColor
        let accent = palette.accent.nsColor
        let codeBg = palette.subtleSurface.withOpacity(palette.isDark ? 0.94 : 0.88).nsColor
        let quoteBg = palette.subtleSurface.withOpacity(palette.isDark ? 0.52 : 0.58).nsColor
        let tableAltBg = palette.subtleSurface.withOpacity(palette.isDark ? 0.56 : 0.44).nsColor

        // TXT shares selection, search and recall rendering, while preserving its
        // literal characters and whitespace instead of interpreting Markdown syntax.
        let lines: [String]
        if isPlainText {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = baseSize * 0.36
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.defaultTabInterval = baseSize * 2.4
            out.append(NSAttributedString(string: markdown, attributes: [
                .font: NSFont.systemFont(ofSize: baseSize),
                .foregroundColor: primary,
                .paragraphStyle: paragraph
            ]))
            lines = []
        } else {
            lines = markdown.components(separatedBy: .newlines)
        }
        let imageReferences = markdownImageReferences(in: lines, baseDirectoryURL: baseDirectoryURL)
        var codeFence: (marker: Character, length: Int, indentation: Int)?
        var codeBuffer: [String] = []
        var inMathBlock = false
        var mathBuffer: [String] = []
        var tableBuffer: [[String]] = []

        func flushCodeBlock() {
            guard !codeBuffer.isEmpty else { return }
            let para = NSMutableParagraphStyle()
            para.headIndent = 16
            para.firstLineHeadIndent = 16
            para.tailIndent = -12
            para.lineSpacing = 4.0
            para.paragraphSpacingBefore = 6
            para.paragraphSpacing = 12
            let str = codeBuffer.joined(separator: "\n") + "\n"
            out.append(NSAttributedString(string: str, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: baseSize * 0.88, weight: .regular),
                .foregroundColor: primary,
                .backgroundColor: codeBg,
                .paragraphStyle: para
            ]))
            codeBuffer.removeAll()
        }

        func flushMathBlock() {
            guard !mathBuffer.isEmpty else { return }
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.paragraphSpacingBefore = 10
            para.paragraphSpacing = 14
            let expr = mathBuffer.joined(separator: " ")
            let mathAttr = formatLaTeXMathExpression(
                expr,
                baseSize: baseSize * 1.12,
                color: accent,
                backgroundColor: codeBg,
                paragraphStyle: para
            )
            out.append(mathAttr)
            out.append(NSAttributedString(string: "\n"))
            mathBuffer.removeAll()
        }

        func flushTableBuffer() {
            guard !tableBuffer.isEmpty else { return }
            var dataRows: [[String]] = []
            for row in tableBuffer {
                let isSeparatorRow = row.allSatisfy { cell in
                    let stripped = cell.trimmingCharacters(in: CharacterSet(charactersIn: " :-"))
                    return stripped.isEmpty && cell.contains("-")
                }
                if isSeparatorRow { continue }
                // Trim stray trailing empty column caused by outer `| ... |` splitting
                var cleaned = row.map { $0.trimmingCharacters(in: .whitespaces) }
                if cleaned.count > 1 && cleaned.last?.isEmpty == true && dataRows.first.map({ cleaned.count > $0.count }) == true {
                    cleaned.removeLast()
                }
                dataRows.append(cleaned)
            }
            guard !dataRows.isEmpty else { tableBuffer.removeAll(); return }
            let colCount = max(1, dataRows.map(\.count).max() ?? 1)

            // Native AppKit NSTextTable for exact multi-column alignment (including CJK + LaTeX math)
            // with zero misaligned ASCII pipes and zero phantom trailing column tint.
            let textTable = NSTextTable()
            textTable.numberOfColumns = colCount
            textTable.collapsesBorders = true
            textTable.hidesEmptyCells = false
            textTable.setContentWidth(100, type: .percentageValueType)
            let borderColor = palette.divider.nsColor

            for (rIdx, rawRow) in dataRows.enumerated() {
                var row = rawRow
                while row.count < colCount { row.append("") }
                let isHeader = (rIdx == 0 && dataRows.count > 1)
                let rowBg: NSColor = if isHeader {
                    palette.selectionFill.nsColor
                } else if rIdx % 2 == 1 {
                    codeBg
                } else {
                    tableAltBg
                }
                let cellFont = NSFont.systemFont(ofSize: baseSize * 0.90, weight: isHeader ? .semibold : .regular)
                let cellColor = isHeader ? primary : secondary

                for cIdx in 0..<colCount {
                    let block = NSTextTableBlock(table: textTable, startingRow: rIdx, rowSpan: 1, startingColumn: cIdx, columnSpan: 1)
                    block.backgroundColor = rowBg
                    block.setBorderColor(borderColor)
                    block.setWidth(0.5, type: .absoluteValueType, for: .border)
                    block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
                    block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)
                    block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
                    block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .maxY)

                    let cellPara = NSMutableParagraphStyle()
                    cellPara.textBlocks = [block]
                    cellPara.lineSpacing = 2.5

                    let cellText = row[cIdx]
                    if cellText.contains("$") {
                        appendInlineMarkdown(
                            cellText,
                            into: out,
                            baseSize: baseSize * 0.90,
                            color: cellColor,
                            accent: accent,
                            codeBg: codeBg,
                            paragraphStyle: cellPara
                        )
                    } else {
                        out.append(NSAttributedString(string: cellText, attributes: [
                            .font: cellFont,
                            .foregroundColor: cellColor,
                            .paragraphStyle: cellPara
                        ]))
                    }
                    out.append(NSAttributedString(string: "\n", attributes: [
                        .font: cellFont,
                        .paragraphStyle: cellPara
                    ]))
                }
            }
            out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 6)]))
            tableBuffer.removeAll()
        }

        for (lineIndex, sourceLine) in lines.enumerated() {
            let rawLine = lineIndex == 0 && sourceLine.hasPrefix("\u{FEFF}")
                ? String(sourceLine.dropFirst()) : sourceLine
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let activeFence = codeFence {
                if let closing = markdownFenceCandidate(rawLine),
                   closing.marker == activeFence.marker, closing.length >= activeFence.length,
                   closing.suffix.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    flushCodeBlock()
                    codeFence = nil
                } else {
                    let indentation = min(activeFence.indentation, rawLine.prefix { $0 == " " }.count)
                    codeBuffer.append(String(rawLine.dropFirst(indentation)))
                }
                continue
            }
            if !inMathBlock, let opening = markdownFenceCandidate(rawLine),
               opening.marker == "~" || !opening.suffix.contains("`") {
                flushTableBuffer()
                codeFence = (opening.marker, opening.length, opening.indentation)
                continue
            }

            // Single-line $$ ... $$ math block
            if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4 {
                flushTableBuffer()
                let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                mathBuffer.append(inner)
                flushMathBlock()
                continue
            }

            if trimmed == "$$" {
                flushTableBuffer()
                if inMathBlock {
                    flushMathBlock()
                    inMathBlock = false
                } else {
                    inMathBlock = true
                }
                continue
            }
            if inMathBlock {
                mathBuffer.append(trimmed)
                continue
            }

            // Markdown pipe table row
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 3 {
                let inner = trimmed.dropFirst().dropLast()
                let cells = inner.split(separator: "|", omittingEmptySubsequences: false).map {
                    String($0).trimmingCharacters(in: .whitespaces)
                }
                tableBuffer.append(cells)
                continue
            } else {
                flushTableBuffer()
            }

            if trimmed.isEmpty {
                out.append(NSAttributedString(string: "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize * 0.45)
                ]))
                continue
            }

            // Horizontal Rule (---, ***, ___)
            if (trimmed == "---" || trimmed == "***" || trimmed == "___") {
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                para.paragraphSpacing = 10
                out.append(NSAttributedString(string: "────────────────\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: palette.divider.nsColor,
                    .paragraphStyle: para
                ]))
                continue
            }

            // The dependency worker and renderer consume the same parsed reference.
            if let reference = imageReferences[lineIndex] {
                let altText = reference.altText
                let resolvedImgURL = reference.url
                let preferredWidth: CGFloat = 520 * CGFloat(max(0.75, min(1.8, zoomScale)))
                let widthLimit = min(preferredWidth, max(1, maximumImageWidth ?? preferredWidth))
                if let image = markdownAttachmentImage(
                    at: resolvedImgURL, maximumWidth: widthLimit,
                    theme: theme, preserveImageColors: preserveImageColors
                ) {
                    let attachment = NSTextAttachment()
                    attachment.image = image
                    let para = NSMutableParagraphStyle()
                    para.alignment = .center
                    para.paragraphSpacingBefore = 6
                    para.paragraphSpacing = 8
                    let imgAttr = NSMutableAttributedString(attachment: attachment)
                    imgAttr.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: imgAttr.length))
                    out.append(imgAttr)
                    out.append(NSAttributedString(string: "\n"))
                    continue
                } else if !altText.isEmpty {
                    out.append(NSAttributedString(string: "[插图：\(altText)]\n", attributes: [
                        .font: NSFont.systemFont(ofSize: baseSize * 0.88),
                        .foregroundColor: secondary
                    ]))
                    continue
                }
            }

            if let heading = markdownHeading(rawLine) {
                let level = heading.level
                let headingText = heading.title
                let mult: CGFloat = switch level {
                case 1: 1.64
                case 2: 1.38
                case 3: 1.20
                default: 1.08
                }
                let headingWeight: NSFont.Weight = level <= 2 ? .bold : .semibold
                let headingInk: NSColor = level <= 4 ? primary : secondary
                let para = NSMutableParagraphStyle()
                para.paragraphSpacingBefore = baseSize * (level == 1 ? 0.94 : 0.80)
                para.paragraphSpacing = baseSize * (level == 1 ? 0.48 : 0.40)
                para.lineHeightMultiple = 1.24
                out.append(NSAttributedString(string: headingText + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize * mult, weight: headingWeight),
                    .foregroundColor: headingInk,
                    .paragraphStyle: para
                ]))
                continue
            }

            if trimmed.hasPrefix(">") {
                let quoteBody = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                let para = NSMutableParagraphStyle()
                para.headIndent = 22
                para.firstLineHeadIndent = 22
                para.tailIndent = -12
                para.lineSpacing = baseSize * 0.38
                para.paragraphSpacingBefore = 3
                para.paragraphSpacing = baseSize * 0.48
                let quoteStart = out.length
                out.append(NSAttributedString(string: "▎ ", attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize, weight: .bold),
                    .foregroundColor: accent,
                    .backgroundColor: quoteBg,
                    .paragraphStyle: para
                ]))
                appendInlineMarkdown(quoteBody, into: out, baseSize: baseSize * 0.96, color: secondary, accent: accent, codeBg: codeBg, paragraphStyle: para)
                if out.length > quoteStart {
                    out.addAttribute(.backgroundColor, value: quoteBg, range: NSRange(location: quoteStart, length: out.length - quoteStart))
                }
                out.append(NSAttributedString(string: "\n"))
                continue
            }

            // Task list & Unordered list
            if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("- [ ] ") {
                let isDone = !trimmed.hasPrefix("- [ ] ")
                let itemBody = String(trimmed.dropFirst(6))
                let para = NSMutableParagraphStyle()
                para.headIndent = 28
                para.firstLineHeadIndent = 10
                para.lineSpacing = baseSize * 0.38
                para.paragraphSpacing = baseSize * 0.36
                out.append(NSAttributedString(string: isDone ? "☑  " : "☐  ", attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize, weight: .semibold),
                    .foregroundColor: isDone ? accent : secondary,
                    .paragraphStyle: para
                ]))
                appendInlineMarkdown(itemBody, into: out, baseSize: baseSize, color: isDone ? secondary : primary, accent: accent, codeBg: codeBg, paragraphStyle: para)
                out.append(NSAttributedString(string: "\n"))
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                let itemBody = String(trimmed.dropFirst(2))
                let para = NSMutableParagraphStyle()
                para.headIndent = 26
                para.firstLineHeadIndent = 10
                para.lineSpacing = baseSize * 0.38
                para.paragraphSpacing = baseSize * 0.36
                out.append(NSAttributedString(string: "•  ", attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize, weight: .bold),
                    .foregroundColor: accent,
                    .paragraphStyle: para
                ]))
                appendInlineMarkdown(itemBody, into: out, baseSize: baseSize, color: primary, accent: accent, codeBg: codeBg, paragraphStyle: para)
                out.append(NSAttributedString(string: "\n"))
                continue
            }

            // Ordered list: "1. item"
            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx > trimmed.startIndex,
               let num = Int(trimmed[..<dotIdx]),
               trimmed[trimmed.index(after: dotIdx)...].hasPrefix(" ") {
                let itemBody = String(trimmed[trimmed.index(dotIdx, offsetBy: 2)...])
                let para = NSMutableParagraphStyle()
                para.headIndent = 28
                para.firstLineHeadIndent = 8
                para.lineSpacing = baseSize * 0.38
                para.paragraphSpacing = baseSize * 0.36
                out.append(NSAttributedString(string: "\(num). ", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: .semibold),
                    .foregroundColor: accent,
                    .paragraphStyle: para
                ]))
                appendInlineMarkdown(itemBody, into: out, baseSize: baseSize, color: primary, accent: accent, codeBg: codeBg, paragraphStyle: para)
                out.append(NSAttributedString(string: "\n"))
                continue
            }

            let para = NSMutableParagraphStyle()
            para.lineSpacing = baseSize * 0.44
            para.paragraphSpacing = baseSize * 0.60
            appendInlineMarkdown(rawLine, into: out, baseSize: baseSize, color: primary, accent: accent, codeBg: codeBg, paragraphStyle: para)
            out.append(NSAttributedString(string: "\n"))
        }
        flushTableBuffer()
        flushCodeBlock()
        flushMathBlock()

        // Apply Excerpt & Recall Mode highlights (anchored to exact UTF-16 range when available,
        // never broadcasting a single highlight across unrelated duplicate occurrences).
        let fullNS = out.string as NSString
        var recallMasks: [(range: NSRange, color: NSColor)] = []
        for ex in excerpts where !ex.text.isEmpty {
            let sw = MarginTokens.swatch(ex.colorIndex)
            let anchoredRange: NSRange? = anchoredRanges[ex.id].flatMap { range in
                guard range.location >= 0, range.length > 0,
                      range.location <= fullNS.length,
                      range.length <= fullNS.length - range.location,
                      fullNS.substring(with: range) == ex.text else { return nil }
                return range
            }
            let targetRange = anchoredRange ?? fullNS.range(of: ex.text, options: [], range: NSRange(location: 0, length: fullNS.length))
            guard targetRange.location != NSNotFound, targetRange.length > 0 else { continue }
            if recallMaskEnabled {
                recallMasks.append((range: targetRange, color: sw.cardHeader.nsColor))
            } else {
                out.addAttributes([
                    .backgroundColor: MarginTokens.readerHighlightFill(
                        colorIndex: ex.colorIndex,
                        theme: theme,
                        selected: false
                    ).nsColor,
                    NSAttributedString.Key.aexusExcerptID: ex.id
                ], range: targetRange)
            }
        }

        // Apply Search highlights using MN4 swatch tokens (zero system color leak)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            var sr = NSRange(location: 0, length: fullNS.length)
            let searchBg = MarginTokens.swatch(4).base.withOpacity(palette.isDark ? 0.42 : 0.52).nsColor
            let searchUnderline = MarginTokens.swatch(8).cardHeader.nsColor
            while sr.location < fullNS.length {
                let found = fullNS.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: sr)
                if found.location == NSNotFound { break }
                out.addAttributes([
                    .backgroundColor: searchBg,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: searchUnderline
                ], range: found)
                let next = found.location + max(1, found.length)
                sr = NSRange(location: next, length: fullNS.length - next)
            }
        }

        // Recall masks have final precedence over search and inline decorations.
        for mask in recallMasks {
            // NSTextView's temporary link attributes must not repaint masked glyphs.
            out.removeAttribute(.link, range: mask.range)
            out.addAttributes([
                .backgroundColor: mask.color,
                .foregroundColor: mask.color,
                .underlineColor: mask.color,
                .strikethroughColor: mask.color,
                .underlineStyle: 0,
                .strikethroughStyle: 0
            ], range: mask.range)
        }

        return out
    }

    @MainActor
    private static let markdownAttachmentCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    @MainActor
    private static func markdownAttachmentImage(
        at url: URL,
        maximumWidth: CGFloat,
        theme: ThemePreset,
        preserveImageColors: Bool
    ) -> NSImage? {
        guard url.isFileURL, maximumWidth.isFinite, maximumWidth > 0 else { return nil }
        let version = NativeReaderSourceVersion(url: url)
        let key = "\(url.standardizedFileURL.path)|\(version?.cacheIdentity ?? "missing")|\(maximumWidth)|\(theme.rawValue)|\(preserveImageColors)" as NSString
        if let cached = markdownAttachmentCache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              rawWidth.isFinite, rawHeight.isFinite, rawWidth > 0, rawHeight > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapsAxes = (5...8).contains(orientation)
        let sourceSize = CGSize(
            width: swapsAxes ? rawHeight : rawWidth,
            height: swapsAxes ? rawWidth : rawHeight
        )
        let scale = min(1, maximumWidth / sourceSize.width)
        let displayedSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let pixelLimit = max(1, Int(min(4096, ceil(max(displayedSize.width, displayedSize.height) * 2))))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let shouldFilter = theme != .lightWhite
            && ((MarginTokens.palette(for: theme).isDark && !preserveImageColors)
                || PDFThemeFilterPipeline.hasLightPaperBackground(decoded))
        let rendered = shouldFilter
            ? PDFThemeFilterPipeline.filteredCGImage(decoded, for: theme, preserveImageColors: preserveImageColors)
            : decoded
        let image = NSImage(cgImage: rendered, size: displayedSize)
        let cost = rendered.bytesPerRow * rendered.height
        if cost <= markdownAttachmentCache.totalCostLimit {
            markdownAttachmentCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    // MARK: - Lightweight CoreText LaTeX Math Formatter (Symbols + Fractions + Super/Subscripts)

    private static let latexCommandSymbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
        "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ",
        "upsilon": "υ", "phi": "φ", "varphi": "ϕ", "chi": "χ",
        "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
        "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "oint": "∮",
        "partial": "∂", "nabla": "∇", "infty": "∞", "sqrt": "√",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
        "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡",
        "cong": "≅", "sim": "∼", "simeq": "≃", "propto": "∝",
        "times": "×", "cdot": "·", "cdots": "⋯", "ldots": "…", "dots": "…",
        "pm": "±", "mp": "∓", "oplus": "⊕", "otimes": "⊗", "circ": "∘", "bullet": "•",
        "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆",
        "supset": "⊃", "supseteq": "⊇", "emptyset": "∅", "varnothing": "∅",
        "cup": "∪", "cap": "∩", "setminus": "∖", "wedge": "∧", "vee": "∨", "land": "∧", "lor": "∨",
        "forall": "∀", "exists": "∃", "nexists": "∄", "neg": "¬", "lnot": "¬",
        "top": "⊤", "bot": "⊥", "vdash": "⊢", "dashv": "⊣", "models": "⊨",
        "rightarrow": "→", "to": "→", "leftarrow": "←", "gets": "←",
        "leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐",
        "Leftrightarrow": "⇔", "iff": "⇔", "implies": "⟹", "impliedby": "⟸", "mapsto": "↦", "hookrightarrow": "↪",
        "hookleftarrow": "↩", "twoheadrightarrow": "↠", "longleftarrow": "⟵",
        "longrightarrow": "⟶", "Longrightarrow": "⟹", "Longleftrightarrow": "⟺",
        "langle": "⟨", "rangle": "⟩", "lceil": "⌈", "rceil": "⌉",
        "lfloor": "⌊", "rfloor": "⌋", "mid": "∣", "parallel": "∥",
        "inf": "inf", "sup": "sup", "lim": "lim", "max": "max", "min": "min",
        "log": "log", "ln": "ln", "exp": "exp", "sin": "sin", "cos": "cos", "tan": "tan",
        "det": "det", "dim": "dim", "ker": "ker", "hom": "hom", "deg": "deg",
        "arg": "arg", "quad": "  ", "qquad": "    ", " ": " ", ",": " ", ";": " ", "!": ""
    ]

    private static let calligraphicMap: [Character: Character] = [
        "A": "𝒜", "B": "ℬ", "C": "𝒞", "D": "𝒟", "E": "ℰ", "F": "ℱ", "G": "𝒢",
        "H": "ℋ", "I": "ℐ", "J": "𝒥", "K": "𝒦", "L": "ℒ", "M": "ℳ", "N": "𝒩",
        "O": "𝒪", "P": "𝒫", "Q": "𝒬", "R": "ℛ", "S": "𝒮", "T": "𝒯", "U": "𝒰",
        "V": "𝒱", "W": "𝒲", "X": "𝒳", "Y": "𝒴", "Z": "𝒵"
    ]

    private static let blackboardMap: [Character: Character] = [
        "A": "𝔸", "B": "𝔹", "C": "ℂ", "D": "𝔻", "E": "𝔼", "F": "𝔽", "G": "𝔾",
        "H": "ℍ", "I": "𝕀", "J": "𝕁", "K": "𝕂", "L": "𝕃", "M": "𝕄", "N": "ℕ",
        "O": "𝕆", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "S": "𝕊", "T": "𝕋", "U": "𝕌",
        "V": "𝕍", "W": "𝕎", "X": "𝕏", "Y": "𝕐", "Z": "ℤ"
    ]

    /// Bounded-token LaTeX normalizer: parses `\command` by full alphabetic identifier boundary
    /// so `\leftarrow` never collides with `\le`, `\inf` never collides with `\in`, etc.
    private static func expandLaTeXCommands(_ input: String) -> String {
        var result = ""
        var i = input.startIndex
        while i < input.endIndex {
            let ch = input[i]
            if ch == "\\" {
                let next = input.index(after: i)
                guard next < input.endIndex else { break }
                if !input[next].isLetter {
                    let sym = String(input[next])
                    result += latexCommandSymbols[sym] ?? sym
                    i = input.index(after: next)
                    continue
                }
                var end = next
                while end < input.endIndex && input[end].isLetter {
                    end = input.index(after: end)
                }
                let cmd = String(input[next..<end])
                i = end

                func readGroupArgument() -> String? {
                    var cursor = i
                    while cursor < input.endIndex && input[cursor] == " " { cursor = input.index(after: cursor) }
                    guard cursor < input.endIndex else { return nil }
                    if input[cursor] == "{", let close = findMatchingBrace(in: input, openBraceAfter: cursor) {
                        let inner = String(input[input.index(after: cursor)..<close])
                        i = input.index(after: close)
                        return inner
                    }
                    let single = String(input[cursor])
                    i = input.index(after: cursor)
                    return single
                }

                switch cmd {
                case "frac", "dfrac", "tfrac":
                    if let num = readGroupArgument(), let den = readGroupArgument() {
                        let eNum = expandLaTeXCommands(num)
                        let eDen = expandLaTeXCommands(den)
                        result += (eNum.count == 1 && eDen.count == 1) ? "\(eNum)⁄\(eDen)" : "(\(eNum))⁄(\(eDen))"
                    } else {
                        result += "⁄"
                    }
                case "mathcal":
                    if let arg = readGroupArgument() {
                        result += String(arg.map { calligraphicMap[$0] ?? $0 })
                    }
                case "mathbb":
                    if let arg = readGroupArgument() {
                        result += String(arg.map { blackboardMap[$0] ?? $0 })
                    }
                case "mathrm", "mathbf", "text", "operatorname", "mathsf", "mathtt", "mathit":
                    if let arg = readGroupArgument() {
                        result += expandLaTeXCommands(arg)
                    }
                case "left", "right", "big", "Big", "bigg", "Bigg":
                    // Consume delimiter modifier; keep the following delimiter token (e.g. `(`, `)`, `[`, `|`).
                    while i < input.endIndex && input[i] == " " { i = input.index(after: i) }
                    if i < input.endIndex && input[i] == "." {
                        i = input.index(after: i)
                    }
                default:
                    if let mapped = latexCommandSymbols[cmd] {
                        result += mapped
                    } else {
                        result += cmd
                    }
                }
            } else {
                result.append(ch)
                i = input.index(after: i)
            }
        }
        return result
    }

    private static func formatLaTeXMathExpression(
        _ rawExpr: String,
        baseSize: CGFloat,
        color: NSColor,
        backgroundColor: NSColor?,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let s = expandLaTeXCommands(rawExpr.trimmingCharacters(in: .whitespacesAndNewlines))

        let mathFont = NSFontManager.shared.convert(
            NSFont.systemFont(ofSize: baseSize, weight: .medium),
            toHaveTrait: .italicFontMask
        )
        let mathSymbolFallbackFont = NSFont(name: "STIXTwoMath-Regular", size: baseSize)
            ?? NSFont(name: "AppleSymbols", size: baseSize)
            ?? NSFont(name: "Times New Roman", size: baseSize)
            ?? NSFont.systemFont(ofSize: baseSize, weight: .medium)
        let out = NSMutableAttributedString()

        func resolvedMathFont(for scalar: UnicodeScalar, preferred: NSFont) -> NSFont {
            var utf16 = Array(String(scalar).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            let ok = CTFontGetGlyphsForCharacters(preferred as CTFont, &utf16, &glyphs, utf16.count)
            if ok && glyphs.allSatisfy({ $0 != 0 }) {
                return preferred
            }
            return mathSymbolFallbackFont
        }

        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: mathFont,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
        if let bg = backgroundColor {
            baseAttrs[.backgroundColor] = bg
        }

        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            if (ch == "^" || ch == "_"), s.index(after: idx) < s.endIndex {
                let isSuper = (ch == "^")
                let nextIdx = s.index(after: idx)
                var scriptContent = ""
                var resumeIdx = nextIdx
                if s[nextIdx] == "{", let closeIdx = findMatchingBrace(in: s, openBraceAfter: nextIdx) {
                    scriptContent = String(s[s.index(after: nextIdx)..<closeIdx])
                    resumeIdx = s.index(after: closeIdx)
                } else {
                    scriptContent = String(s[nextIdx])
                    resumeIdx = s.index(after: nextIdx)
                }
                let nested = formatLaTeXMathExpression(
                    scriptContent,
                    baseSize: max(9, baseSize * 0.74),
                    color: color,
                    backgroundColor: backgroundColor,
                    paragraphStyle: paragraphStyle
                )
                let mutableNested = NSMutableAttributedString(attributedString: nested)
                let baseDelta = isSuper ? baseSize * 0.34 : -baseSize * 0.22
                mutableNested.enumerateAttribute(.baselineOffset, in: NSRange(location: 0, length: mutableNested.length)) { val, r, _ in
                    let existing = (val as? CGFloat) ?? 0
                    mutableNested.addAttribute(.baselineOffset, value: baseDelta + existing, range: r)
                }
                out.append(mutableNested)
                idx = resumeIdx
                continue
            }
            if ch == "{" || ch == "}" {
                idx = s.index(after: idx)
                continue
            }
            var charAttrs = baseAttrs
            if let firstScalar = ch.unicodeScalars.first {
                charAttrs[.font] = resolvedMathFont(for: firstScalar, preferred: mathFont)
            }
            out.append(NSAttributedString(string: String(ch), attributes: charAttrs))
            idx = s.index(after: idx)
        }
        return out
    }

    private static func findMatchingBrace(in str: String, openBraceAfter openIdx: String.Index) -> String.Index? {
        guard openIdx < str.endIndex, str[openIdx] == "{" else { return nil }
        var depth = 1
        var cur = str.index(after: openIdx)
        while cur < str.endIndex {
            if str[cur] == "{" { depth += 1 }
            else if str[cur] == "}" {
                depth -= 1
                if depth == 0 { return cur }
            }
            cur = str.index(after: cur)
        }
        return nil
    }

    private static func appendInlineMarkdown(
        _ line: String,
        into target: NSMutableAttributedString,
        baseSize: CGFloat,
        color: NSColor,
        accent: NSColor,
        codeBg: NSColor,
        paragraphStyle: NSParagraphStyle
    ) {
        var idx = line.startIndex
        let regularFont = NSFont.systemFont(ofSize: baseSize, weight: .regular)
        let boldFont = NSFont.systemFont(ofSize: baseSize, weight: .bold)
        let italicFont = NSFontManager.shared.convert(regularFont, toHaveTrait: .italicFontMask)
        let codeFont = NSFont.monospacedSystemFont(ofSize: baseSize * 0.90, weight: .regular)

        while idx < line.endIndex {
            // Inline code `...`
            if line[idx...].hasPrefix("`") {
                let afterTick = line.index(after: idx)
                if afterTick < line.endIndex, let closing = line[afterTick...].firstIndex(of: "`") {
                    let codeText = String(line[afterTick..<closing])
                    target.append(NSAttributedString(string: codeText, attributes: [
                        .font: codeFont,
                        .foregroundColor: accent,
                        .backgroundColor: codeBg,
                        .paragraphStyle: paragraphStyle
                    ]))
                    idx = line.index(after: closing)
                    continue
                }
            }
            // Inline math $...$
            if line[idx...].hasPrefix("$") && !line[idx...].hasPrefix("$$") {
                let afterDollar = line.index(after: idx)
                if afterDollar < line.endIndex, let closing = line[afterDollar...].firstIndex(of: "$"), closing > afterDollar {
                    let expr = String(line[afterDollar..<closing])
                    target.append(formatLaTeXMathExpression(
                        expr,
                        baseSize: baseSize * 1.02,
                        color: accent,
                        backgroundColor: codeBg,
                        paragraphStyle: paragraphStyle
                    ))
                    idx = line.index(after: closing)
                    continue
                }
            }
            // Bold **...**
            if line[idx...].hasPrefix("**") {
                let afterStars = line.index(idx, offsetBy: 2)
                if afterStars < line.endIndex, let closingRange = line[afterStars...].range(of: "**") {
                    let boldText = String(line[afterStars..<closingRange.lowerBound])
                    target.append(NSAttributedString(string: boldText, attributes: [
                        .font: boldFont,
                        .foregroundColor: color,
                        .paragraphStyle: paragraphStyle
                    ]))
                    idx = closingRange.upperBound
                    continue
                }
            }
            // Strikethrough ~~...~~
            if line[idx...].hasPrefix("~~") {
                let afterTildes = line.index(idx, offsetBy: 2)
                if afterTildes < line.endIndex, let closingRange = line[afterTildes...].range(of: "~~") {
                    let strikeText = String(line[afterTildes..<closingRange.lowerBound])
                    target.append(NSAttributedString(string: strikeText, attributes: [
                        .font: regularFont,
                        .foregroundColor: color.withAlphaComponent(0.65),
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .paragraphStyle: paragraphStyle
                    ]))
                    idx = closingRange.upperBound
                    continue
                }
            }
            // Italic *...*
            if line[idx...].hasPrefix("*") {
                let afterStar = line.index(after: idx)
                if afterStar < line.endIndex, let closing = line[afterStar...].firstIndex(of: "*"), closing > afterStar {
                    let itText = String(line[afterStar..<closing])
                    target.append(NSAttributedString(string: itText, attributes: [
                        .font: italicFont,
                        .foregroundColor: color,
                        .paragraphStyle: paragraphStyle
                    ]))
                    idx = line.index(after: closing)
                    continue
                }
            }
            // Markdown Link [title](url)
            if line[idx...].hasPrefix("[") {
                let afterBracket = line.index(after: idx)
                if afterBracket < line.endIndex,
                   let midRange = line[afterBracket...].range(of: "]("),
                   let endParen = line[midRange.upperBound...].firstIndex(of: ")") {
                    let linkLabel = String(line[afterBracket..<midRange.lowerBound])
                    let linkHref = String(line[midRange.upperBound..<endParen])
                    var linkAttrs: [NSAttributedString.Key: Any] = [
                        .font: regularFont,
                        .foregroundColor: accent,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .paragraphStyle: paragraphStyle
                    ]
                    if let url = URL(string: linkHref) {
                        linkAttrs[.link] = url
                    }
                    target.append(NSAttributedString(string: linkLabel, attributes: linkAttrs))
                    idx = line.index(after: endParen)
                    continue
                }
            }

            let nextSpecial = line[line.index(after: idx)...].firstIndex(where: {
                $0 == "`" || $0 == "*" || $0 == "$" || $0 == "~" || $0 == "["
            }) ?? line.endIndex
            let plain = String(line[idx..<nextSpecial])
            target.append(NSAttributedString(string: plain, attributes: [
                .font: regularFont,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle
            ]))
            idx = nextSpecial
        }
    }
}

// MARK: - 2. Native Image Document Reader (Zoom/Pan + Rect Crop + Offline Vision OCR + Extend Margin + Pulse)

/// CGImage produced by ImageIO is immutable; AppKit objects stay on MainActor.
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
