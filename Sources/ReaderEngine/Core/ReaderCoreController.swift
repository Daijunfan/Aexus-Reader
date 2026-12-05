import Foundation
import SwiftUI
import AppKit
import PDFKit
import Vision
import MarginCore

private enum ReaderFindLimits {
    static let pdfMatches = 10_000
    static let sectionMatches = 2_000
    static let highlightedMatches = 128
}

private struct ReaderFindIdentity: Equatable, Sendable {
    let generation: UInt64
    let documentID: String
    let filePath: String
    let format: DocumentFormat
    let query: String
}

private struct ReaderPDFTextMatch: Sendable {
    enum Location: Sendable {
        case nativeRange(NSRange)
        case ocrPage
    }

    let pageIndex: Int
    let location: Location

    var isOCRPage: Bool {
        if case .ocrPage = location { return true }
        return false
    }
}

private struct ReaderFindResult: Sendable {
    var pdfMatches: [ReaderPDFTextMatch] = []
    var sectionPages: [Int] = []
    var pageCount: Int?
    var reachedLimit = false
    var failureMessage: String?
}

/// Restores the first hit on the closest page in a list sorted by page number.
func readerFindRestorationIndex<Match>(
    in matches: [Match], nearestTo target: Int, pageIndex: KeyPath<Match, Int>
) -> Int? {
    guard !matches.isEmpty else { return nil }

    func firstIndex(atOrAfter page: Int, before end: Int) -> Int {
        var lower = 0
        var upper = end
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if matches[middle][keyPath: pageIndex] < page {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    func distance(from lower: Int, to upper: Int) -> UInt {
        // Across zero the exact distance can exceed Int.max, but fits in UInt.
        if lower < 0, upper >= 0 { return lower.magnitude + upper.magnitude }
        return UInt(upper - lower)
    }

    let right = firstIndex(atOrAfter: target, before: matches.count)
    guard right > 0 else { return 0 }
    let leftPage = matches[right - 1][keyPath: pageIndex]
    if right < matches.count {
        let rightPage = matches[right][keyPath: pageIndex]
        if distance(from: target, to: rightPage) < distance(from: leftPage, to: target) {
            return right
        }
    }
    // The previous item can be the last of several matches on the winning page.
    return firstIndex(atOrAfter: leftPage, before: right)
}

/// One executor owns every search handle. Only value descriptors cross back to AppKit.
/// The synchronous actor method cannot reenter while a PDF/EPUB/FTS read is in progress.
private actor ReaderFindWorker {
    static let shared = ReaderFindWorker()

    func search(_ identity: ReaderFindIdentity, database: MarginDatabase) throws -> ReaderFindResult {
        try Task.checkCancellation()
        if identity.format == .pdf {
            return try searchPDF(identity, database: database)
        }

        var result = ReaderFindResult()
        var unreadableEPUB = false
        if identity.format == .epub {
            let book = NativeEPUBParser.parseBook(at: URL(fileURLWithPath: identity.filePath))
            try Task.checkCancellation()
            if let book {
                result.pageCount = max(1, book.sections.count)
                for section in book.sections {
                    try Task.checkCancellation()
                    guard section.plainText.localizedCaseInsensitiveContains(identity.query)
                            || section.title.localizedCaseInsensitiveContains(identity.query) else { continue }
                    if result.sectionPages.count == ReaderFindLimits.sectionMatches {
                        result.reachedLimit = true
                        break
                    }
                    result.sectionPages.append(section.index)
                }
            } else {
                unreadableEPUB = true
            }
        }

        var indexFailureMessage: String?
        if result.sectionPages.isEmpty {
            try Task.checkCancellation()
            do {
                let plan = try MarginSearchQueryPlan(literalText: identity.query)
                let hits = try database.searchFTSValidated(
                    plan: plan, documentID: identity.documentID,
                    kinds: [.documentPage, .ocrText], limit: 120
                )
                try Task.checkCancellation()
                result.sectionPages = Array(Set(hits.compactMap(\.pageIndex).filter { $0 >= 0 })).sorted()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                // A failed index must not prevent the direct Markdown text fallback.
                indexFailureMessage = "索引搜索失败：\(error.localizedDescription)"
            }
        }

        if result.sectionPages.isEmpty, identity.format == .markdown {
            try Task.checkCancellation()
            let text = (try? String(contentsOfFile: identity.filePath, encoding: .utf8))
                ?? (try? String(contentsOfFile: identity.filePath, encoding: .isoLatin1))
            try Task.checkCancellation()
            if let text {
                if text.localizedCaseInsensitiveContains(identity.query) {
                    result.sectionPages = [0]
                }
            } else {
                result.failureMessage = "无法读取文档文本"
            }
        } else if result.sectionPages.isEmpty, unreadableEPUB {
            result.failureMessage = "无法读取 EPUB 文档"
        }
        if result.sectionPages.isEmpty, let indexFailureMessage {
            if let sourceFailure = result.failureMessage {
                result.failureMessage = "\(sourceFailure)；\(indexFailureMessage)"
            } else {
                result.failureMessage = indexFailureMessage
            }
        }
        try Task.checkCancellation()
        return result
    }

    private func searchPDF(_ identity: ReaderFindIdentity, database: MarginDatabase) throws -> ReaderFindResult {
        try Task.checkCancellation()
        guard let document = PDFDocument(url: URL(fileURLWithPath: identity.filePath)) else {
            return ReaderFindResult(failureMessage: "无法读取用于搜索的 PDF")
        }
        try Task.checkCancellation()
        guard !document.isLocked else {
            return ReaderFindResult(failureMessage: "此 PDF 的后台搜索需要解锁"
            )
        }

        var result = ReaderFindResult(pageCount: document.pageCount)
        for pageIndex in 0..<document.pageCount {
            try Task.checkCancellation()
            let remaining = ReaderFindLimits.pdfMatches - result.pdfMatches.count
            let pageResult = try autoreleasepool { () throws -> (matches: [ReaderPDFTextMatch], hasMore: Bool) in
                try Task.checkCancellation()
                guard let page = document.page(at: pageIndex) else { return ([], false) }
                let source = (page.string ?? "") as NSString
                try Task.checkCancellation()
                var cursor = 0
                var matches: [ReaderPDFTextMatch] = []
                while cursor < source.length {
                    try Task.checkCancellation()
                    let range = source.range(
                        of: identity.query, options: [.caseInsensitive, .diacriticInsensitive],
                        range: NSRange(location: cursor, length: source.length - cursor)
                    )
                    guard range.location != NSNotFound, range.length > 0 else { break }
                    // Look for one extra match so the UI's "+" means strictly more.
                    if matches.count == remaining { return (matches, true) }
                    matches.append(ReaderPDFTextMatch(pageIndex: pageIndex, location: .nativeRange(range)))
                    cursor = range.location + range.length
                }
                if matches.isEmpty {
                    try Task.checkCancellation()
                    // OCR text has its own character offsets and no guaranteed PDFKit
                    // geometry. Reuse the persisted page index without inventing a
                    // native selection or scanning OCR text on the UI actor.
                    let ocrText = database.getDocumentPageText(
                        documentID: identity.documentID, pageIndex: pageIndex
                    )?.ocrText
                    try Task.checkCancellation()
                    if let ocrText, ocrText.range(
                        of: identity.query, options: [.caseInsensitive, .diacriticInsensitive]
                    ) != nil {
                        if remaining == 0 { return ([], true) }
                        matches.append(ReaderPDFTextMatch(pageIndex: pageIndex, location: .ocrPage))
                    }
                }
                return (matches, false)
            }
            result.pdfMatches.append(contentsOf: pageResult.matches)
            if pageResult.hasMore {
                result.reachedLimit = true
                break
            }
        }
        try Task.checkCancellation()
        return result
    }
}

// MARK: - Extensible Overlay Slot for M2 (`Annotations`) Seamless Composition

@MainActor
public final class ReaderCoreOverlayRegistry {
    public static let shared = ReaderCoreOverlayRegistry()
    /// Optional custom annotation overlay builder over a `PDFView` pane (`(store, document, pdfView) -> AnyView`).
    public var makePDFAnnotationOverlay: ((MarginWorkspaceStore, MarginDocument, PDFView?) -> AnyView)?
    /// Optional custom bottom/floating annotation toolbar builder.
    public var makeFloatingAnnotationToolbar: ((MarginWorkspaceStore, MarginDocument) -> AnyView)?
    private init() {}
}

// MARK: - Unified 120Hz Reader Core Controller (`ReaderCoreController`)

@MainActor
public final class ReaderCoreController: ObservableObject {
    @Published public var isFindBarVisible: Bool = false {
        didSet {
            let bridge = ReaderEngineBridgeRegistry.shared
            if bridge.findController === self {
                bridge.isFindBarPresented = isFindBarVisible
            }
            if oldValue && !isFindBarVisible { clearFind() }
        }
    }
    @Published public var findQuery: String = ""
    @Published public var findMatchCount: Int = 0
    @Published public var currentFindMatchIndex: Int = 0
    @Published public private(set) var isFinding = false
    @Published public private(set) var findResultLimitReached = false
    @Published public private(set) var findFailureMessage: String?

    public var findStatusText: String {
        if isFinding { return "搜索中…" }
        if findFailureMessage != nil { return "搜索不可用" }
        guard findMatchCount > 0 else { return "无匹配" }
        let isOCRPage = currentPDFMatches.indices.contains(currentFindMatchIndex)
            && currentPDFMatches[currentFindMatchIndex].isOCRPage
        let scopeLabel = isOCRPage ? " · OCR 页级" : ""
        return "\(currentFindMatchIndex + 1) / \(findMatchCount)\(findResultLimitReached ? "+" : "")\(scopeLabel)"
    }

    @Published public var isPageJumpPopoverPresented: Bool = false
    @Published public var pageJumpInputText: String = "1"
    @Published public var isSecondaryPageJumpPopoverPresented: Bool = false
    @Published public var secondaryPageJumpInputText: String = "1"
    @Published public var marginExpansion: PageMarginExpansion = .none
    @Published public var currentTOC: [TOCItem] = []

    /// Active text or region selection inside the PDF pane (when built-in handler is active)
    @Published public var activeSelectedText: String = ""
    @Published public var activeSelectionPageIndex: Int = 0
    @Published public var activeSelectionBounds: CGRect? = nil
    @Published public var activeSelectionPDFRects: [CodableRect] = []
    @Published public var revealedRecallExcerptIDs: Set<String> = []

    public func clearActiveSelection() {
        if !activeSelectedText.isEmpty { activeSelectedText = "" }
        if activeSelectionPageIndex != 0 { activeSelectionPageIndex = 0 }
        if activeSelectionBounds != nil { activeSelectionBounds = nil }
        if !activeSelectionPDFRects.isEmpty { activeSelectionPDFRects = [] }
    }
    @Published public var showFloatingToolCapsule: Bool = true
    @Published public var pdfViewReadyGeneration: Int = 0
    @Published public var primaryPDFReloadGeneration: Int = 0
    @Published public var secondaryPDFReloadGeneration: Int = 0
    @Published public var primaryPDFLoadError: (documentID: String, reason: String)? = nil
    @Published public var secondaryPDFLoadError: (documentID: String, reason: String)? = nil
    public var pendingPulseJump: PulseJumpRequest? = nil
    private var consumedPulseJumpIDs: Set<UUID> = []
    private var consumedPulseJumpOrder: [UUID] = []

    public weak var primaryPDFView: PDFView?
    public weak var secondaryPDFView: PDFView?
    public weak var primaryPulseOverlay: PDFPulseOverlayNSView?
    public var mountedPrimaryFilePath: String? = nil

    public func hasConsumedPulse(_ id: UUID) -> Bool {
        consumedPulseJumpIDs.contains(id)
    }

    public func registerMountedPDFView(_ pdfView: PDFView, pulseOverlay: PDFPulseOverlayNSView, isPrimary: Bool = true) {
        if isPrimary {
            let changed = (self.primaryPDFView !== pdfView)
            self.primaryPDFView = pdfView
            self.primaryPulseOverlay = pulseOverlay
            if changed {
                Task { @MainActor [weak self] in
                    self?.pdfViewReadyGeneration &+= 1
                }
            }
        } else {
            let changed = (self.secondaryPDFView !== pdfView)
            self.secondaryPDFView = pdfView
            if changed {
                Task { @MainActor [weak self] in
                    self?.pdfViewReadyGeneration &+= 1
                }
            }
        }
    }

    private var currentPDFMatches: [ReaderPDFTextMatch] = []
    private var currentNonPDFMatchPages: [Int] = []
    private var nonPDFPageCountHint: Int?
    private var findGeneration: UInt64 = 0
    private var activeFindIdentity: ReaderFindIdentity?
    private weak var findStore: MarginWorkspaceStore?
    private weak var searchedPDFView: PDFView?
    private weak var searchedPDFDocument: PDFDocument?
    private var findDebounceTask: Task<Void, Never>?
    private var findWorkerTask: Task<Void, Never>?
    private var inFlightFindGeneration: UInt64?
    private var pendingFindReady = false
    private var shouldNavigateToFirstFindMatch = true
    private var suppressHistoryRecording: Bool = false
    private var pendingSmartCropRequests: [String: (token: UUID, enabled: Bool)] = [:]
    private var tocLoadTask: Task<Void, Never>?
    private var tocWorker: Task<[TOCItem], Never>?
    private var tocGeneration: UInt64 = 0

    public init() {
        self.marginExpansion = .none
    }

    deinit {
        findDebounceTask?.cancel()
        findWorkerTask?.cancel()
        tocLoadTask?.cancel()
        tocWorker?.cancel()
    }

    /// Reader metadata is loaded off-main even with the page finder closed.
    /// Native EPUB/Markdown renderers continue to supply their own source outline.
    public func refreshPrimaryTOC(in store: MarginWorkspaceStore) {
        tocGeneration &+= 1
        tocLoadTask?.cancel()
        tocWorker?.cancel()
        tocLoadTask = nil
        tocWorker = nil
        guard let document = store.activeDocument, document.format == .pdf, !document.isTrashed else { return }
        let generation = tocGeneration
        let database = store.database
        let worker = Task.detached(priority: .utility) {
            let native = await ReaderCoreTOCSourceCache.shared.source(for: document)
            guard !Task.isCancelled else { return [TOCItem]() }
            return DocumentTOCEngine.resolveTOC(sourceItems: native, for: document, database: database)
        }
        tocWorker = worker
        tocLoadTask = Task { @MainActor [weak self, weak store] in
            let items = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, let self, let store,
                  self.tocGeneration == generation,
                  store.activeDocument?.id == document.id,
                  store.activeDocument?.filePath == document.filePath else { return }
            self.currentTOC = items
            self.tocWorker = nil
            self.tocLoadTask = nil
        }
    }

    /// Store navigation can precede SwiftUI mounting the new PDF. Keep native
    /// commands on the requested document while the store retains queued intent.
    private func mountedPrimaryPDFView(in store: MarginWorkspaceStore) -> PDFView? {
        guard let document = store.activeDocument, document.format == .pdf, !document.isTrashed,
              mountedPrimaryFilePath == document.filePath,
              let pdfView = primaryPDFView,
              let sourceURL = pdfView.readerSourceDocument?.documentURL, sourceURL.isFileURL,
              sourceURL.standardizedFileURL == URL(fileURLWithPath: document.filePath).standardizedFileURL else {
            return nil
        }
        return pdfView
    }

    // MARK: - Zoom Controls (120Hz Smooth Scaling)

    public func zoomIn(store: MarginWorkspaceStore) {
        if let pdfView = mountedPrimaryPDFView(in: store) {
            if let native = pdfView as? MarginInteractivePDFView {
                let next = CGFloat(ReaderZoomLimits.clamp(Double(native.effectiveDiscreteZoomBaseScale) * 1.18))
                native.animateAnchoredZoom(next, at: CGPoint(x: native.bounds.midX, y: native.bounds.midY))
                store.readerZoomScale = Double(next)
            } else {
                let next = CGFloat(ReaderZoomLimits.clamp(Double(pdfView.scaleFactor) * 1.18))
                pdfView.autoScales = false
                pdfView.scaleFactor = next
                store.readerZoomScale = Double(next)
            }
        } else {
            let factor = store.activeDocument?.format == .pdf ? 1.18 : 1.15
            store.readerZoomScale = ReaderZoomLimits.clamp(store.readerZoomScale * factor)
        }
    }

    public func zoomOut(store: MarginWorkspaceStore) {
        if let pdfView = mountedPrimaryPDFView(in: store) {
            if let native = pdfView as? MarginInteractivePDFView {
                let next = CGFloat(ReaderZoomLimits.clamp(Double(native.effectiveDiscreteZoomBaseScale) / 1.18))
                native.animateAnchoredZoom(next, at: CGPoint(x: native.bounds.midX, y: native.bounds.midY))
                store.readerZoomScale = Double(next)
            } else {
                let next = CGFloat(ReaderZoomLimits.clamp(Double(pdfView.scaleFactor) / 1.18))
                pdfView.autoScales = false
                pdfView.scaleFactor = next
                store.readerZoomScale = Double(next)
            }
        } else {
            let factor = store.activeDocument?.format == .pdf ? 1.18 : 1.15
            store.readerZoomScale = ReaderZoomLimits.clamp(store.readerZoomScale / factor)
        }
    }

    public func zoomActualSize(store: MarginWorkspaceStore) {
        if let pdfView = mountedPrimaryPDFView(in: store) {
            if let native = pdfView as? MarginInteractivePDFView {
                native.animateAnchoredZoom(1, at: CGPoint(x: native.bounds.midX, y: native.bounds.midY))
            } else {
                pdfView.autoScales = false
                pdfView.scaleFactor = 1
            }
        }
        store.readerZoomScale = 1.0
    }

    public func zoomToFitWidth(store: MarginWorkspaceStore) {
        if let pdfView = mountedPrimaryPDFView(in: store) {
            if let readerView = pdfView as? MarginInteractivePDFView {
                readerView.fitDocumentToWidth(animated: true)
            } else {
                pdfView.autoScales = true
            }
            store.readerZoomScale = Double(pdfView.scaleFactor)
        } else {
            store.readerZoomScale = 1.0
        }
    }

    // MARK: - Page Navigation & Reading History (`⌘[` / `⌘]`)

    /// CLI and reader controls share native viewport stepping. Cached EPUB positions
    /// survive tabs, so require a real mounted text host before accepting a command.
    func handleViewportNavigation(_ command: ReaderViewportNavigationCommand, in store: MarginWorkspaceStore) -> Bool {
        guard let document = store.activeDocument, !document.isTrashed else { return false }
        if document.format == .epub {
            let navigation = EPUBReaderNavigationCenter.shared
            guard let location = navigation.location(for: document.id),
                  location.sectionIndex == store.activePageIndex,
                  let text = mountedEPUBText(documentID: document.id, sectionIndex: location.sectionIndex) else { return false }
            let mountedScroll = text.enclosingScrollView
            let contentFits = (mountedScroll?.documentView?.frame.height ?? 0) <= (mountedScroll?.contentView.bounds.height ?? 0) + 0.001
            let atStart = location.sectionIndex == 0 && location.sectionProgress <= 0.0001
            let atEnd = location.sectionIndex >= location.sectionCount - 1 &&
                (store.readerDisplayMode == .twoPage
                    ? location.viewportPageIndex + 2 >= location.viewportPageCount
                    : contentFits || location.sectionProgress >= 0.9999)
            switch command {
            case .scroll(let points):
                guard points.isFinite, let scroll = text.enclosingScrollView else { return false }
                guard abs(points) > 0.0001, !(points < 0 && atStart), !(points > 0 && atEnd) else { return true }
                if store.readerDisplayMode != .continuous {
                    store.recordReadingJump(fromDocID: document.id, fromPage: location.sectionIndex)
                    navigation.step(documentID: document.id, direction: points > 0 ? 1 : -1)
                } else {
                    let maximum = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
                    let current = scroll.contentView.bounds.origin.y
                    let target = min(maximum, max(0, current + CGFloat(points)))
                    store.recordReadingJump(fromDocID: document.id, fromPage: location.sectionIndex)
                    if abs(target - current) > 0.0001 {
                        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: target))
                        scroll.reflectScrolledClipView(scroll.contentView)
                    } else {
                        navigation.step(documentID: document.id, direction: points > 0 ? 1 : -1)
                    }
                }
            case .step(let direction):
                guard direction != 0 else { return true }
                guard !(direction < 0 && atStart), !(direction > 0 && atEnd) else { return true }
                store.recordReadingJump(fromDocID: document.id, fromPage: location.sectionIndex)
                navigation.step(documentID: document.id, direction: direction)
            case .seek(let fraction):
                guard fraction.isFinite, (0...1).contains(fraction),
                      navigation.destination(documentID: document.id, bookProgress: fraction) != nil else { return false }
                if abs(location.bookProgress - fraction) > 0.0001 {
                    store.recordReadingJump(fromDocID: document.id, fromPage: location.sectionIndex)
                    navigation.seek(documentID: document.id, bookProgress: fraction)
                }
            }
            return true
        }
        guard document.format == .pdf, let pdfView = mountedPrimaryPDFView(in: store),
              pdfView.window != nil, pdfView.readerPageCount > 0 else { return false }
        let pageCount = pdfView.readerPageCount
        let current = min(max(0, store.activePageIndex), pageCount - 1)
        let target: Int
        switch command {
        case .scroll(let points):
            guard points.isFinite, let scroll = pdfView.documentView?.enclosingScrollView,
                  let content = scroll.documentView else { return false }
            let maximum = max(0, content.bounds.height - scroll.contentView.bounds.height)
            let currentY = scroll.contentView.bounds.origin.y
            let targetY = min(maximum, max(0, currentY + CGFloat(points) * (content.isFlipped ? 1 : -1)))
            if abs(targetY - currentY) > 0.0001 {
                captureCurrentViewport(in: store)
                store.recordReadingJump(fromDocID: document.id, fromPage: current)
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: targetY))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            return true
        case .step(let direction):
            target = direction > 0 ? min(pageCount - 1, current + 1) : (direction < 0 ? max(0, current - 1) : current)
        case .seek(let fraction):
            guard fraction.isFinite, (0...1).contains(fraction) else { return false }
            target = ReaderPageNavigationModel.pageIndex(fraction: fraction, pageCount: pageCount)
        }
        if target != current { jumpToPage(target, in: store) }
        return true
    }

    private func mountedEPUBText(documentID: String, sectionIndex: Int) -> MarginReaderSelectableTextView? {
        var candidates = NSApplication.shared.windows.compactMap(\.contentView)
        while let view = candidates.popLast() {
            if let text = view as? MarginReaderSelectableTextView,
               text.readerDocumentID == documentID, text.readerPageIndex == sectionIndex,
               text.identifier?.rawValue.hasPrefix("reader.epub.") == true,
               text.window != nil, !text.isHiddenOrHasHiddenAncestor, !text.visibleRect.isEmpty { return text }
            candidates.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// PDF labels can use roman front matter or printed numbering independently
    /// of the physical one-based page index shown next to them.
    public func pdfPageLabel(pageIndex: Int, documentID: String, in store: MarginWorkspaceStore) -> String? {
        guard store.activeDocument?.id == documentID,
              let pdf = mountedPrimaryPDFView(in: store)?.readerSourceDocument,
              pageIndex >= 0, pageIndex < pdf.pageCount else { return nil }
        return pdf.page(at: pageIndex)?.label
    }

    private func captureCurrentViewport(in store: MarginWorkspaceStore) {
        (mountedPrimaryPDFView(in: store) as? MarginInteractivePDFView)?.recordViewportLocation()
    }

    public func jumpToPage(_ targetPageZeroBased: Int, in store: MarginWorkspaceStore, recordHistory: Bool = true) {
        guard let doc = store.activeDocument, !doc.isTrashed else { return }
        let knownMaxCount: Int = {
            var count = max(1, doc.pageCount)
            // The native renderer owns section metadata; a completed background search
            // can supplement it without reparsing an EPUB on the UI actor during a jump.
            if let identity = activeFindIdentity,
               identity.documentID == doc.id, identity.filePath == doc.filePath {
                count = max(count, nonPDFPageCountHint ?? 0)
                if let maxMatch = currentNonPDFMatchPages.max() {
                    count = max(count, maxMatch + 1)
                }
            }
            return count
        }()
        let clamped = max(0, min(max(1, knownMaxCount) - 1, targetPageZeroBased))
        let previousPage = store.activePageIndex
        captureCurrentViewport(in: store)

        if knownMaxCount > doc.pageCount {
            do {
                // Merge the discovered count into a fresh record under the database lock,
                // preserving concurrent progress/metadata writes from the store's worker.
                let database = store.database
                let savedCount = try database.inTransaction { () -> Int? in
                    guard var current = database.getDocument(id: doc.id) else { return nil }
                    if current.pageCount < knownMaxCount {
                        current.pageCount = knownMaxCount
                        try database.upsertDocument(current)
                    }
                    return current.pageCount
                }
                if let savedCount {
                    // updateDocumentProgress clamps against cached metadata first.
                    if var current = store.activeDocument, current.id == doc.id,
                       current.pageCount < savedCount {
                        current.pageCount = savedCount
                        store.activeDocument = current
                    }
                    if let index = store.mountedDocuments.firstIndex(where: { $0.id == doc.id }),
                       store.mountedDocuments[index].pageCount < savedCount {
                        store.mountedDocuments[index].pageCount = savedCount
                    }
                    if let index = store.documents.firstIndex(where: { $0.id == doc.id }),
                       store.documents[index].pageCount < savedCount {
                        store.documents[index].pageCount = savedCount
                    }
                }
            } catch {
                store.showToast("文档页数更新失败：\(error.localizedDescription)")
                return
            }
        }

        let epubLocation = doc.format == .epub ? EPUBReaderNavigationCenter.shared.location(for: doc.id) : nil
        let changesPosition = clamped != previousPage || (epubLocation?.sectionProgress ?? 0) > 0.002
        if recordHistory && !suppressHistoryRecording && changesPosition {
            store.recordReadingJump(fromDocID: doc.id, fromPage: previousPage)
        }

        store.updateDocumentProgress(documentID: doc.id, pageIndex: clamped)
        if doc.format == .epub {
            EPUBReaderNavigationCenter.shared.seek(documentID: doc.id, sectionIndex: clamped, fraction: 0)
        }
        guard store.activeDocument?.id == doc.id,
              store.activeDocument?.filePath == doc.filePath,
              store.activePageIndex == clamped else { return }
        if let pdfView = mountedPrimaryPDFView(in: store),
           let page = pdfView.readerPage(at: clamped) {
            if let native = pdfView as? MarginInteractivePDFView {
                native.goToVisualPageStart(page)
            } else {
                pdfView.go(to: page)
            }
        }
    }

    public func jumpSecondaryDocumentToPage(_ targetPageZeroBased: Int, documentID: String, in store: MarginWorkspaceStore) {
        guard store.secondaryReferenceDocumentID == documentID,
              let secDoc = store.mountedDocuments.first(where: { $0.id == documentID && !$0.isTrashed })
                ?? store.documents.first(where: { $0.id == documentID && !$0.isTrashed }),
              secDoc.id != store.activeDocument?.id else { return }
        let clamped = max(0, min(max(1, secDoc.pageCount) - 1, targetPageZeroBased))
        store.updateDocumentProgress(documentID: secDoc.id, pageIndex: clamped)
        if secDoc.format == .epub {
            EPUBReaderNavigationCenter.shared.seek(documentID: secDoc.id, sectionIndex: clamped, fraction: 0)
        }
        if secDoc.format == .pdf,
           let pdfView = secondaryPDFView,
           let pdfDoc = pdfView.readerSourceDocument,
           let sourceURL = pdfDoc.documentURL, sourceURL.isFileURL,
           sourceURL.standardizedFileURL == URL(fileURLWithPath: secDoc.filePath).standardizedFileURL,
           clamped < pdfDoc.pageCount,
           let page = pdfView.readerPage(at: clamped) {
            if let native = pdfView as? MarginInteractivePDFView {
                native.goToVisualPageStart(page)
            } else {
                pdfView.go(to: page)
            }
        }
    }

    public func navigateBack(in store: MarginWorkspaceStore) {
        captureCurrentViewport(in: store)
        suppressHistoryRecording = true
        defer { suppressHistoryRecording = false }
        store.navigateReadingBack()
    }

    public func navigateForward(in store: MarginWorkspaceStore) {
        captureCurrentViewport(in: store)
        suppressHistoryRecording = true
        defer { suppressHistoryRecording = false }
        store.navigateReadingForward()
    }

    // MARK: - SmartCrop & Margin Expansion Toggle

    public func toggleSmartCrop(in store: MarginWorkspaceStore) {
        guard let document = store.activeDocument, document.format == .pdf, !document.isTrashed else { return }
        let documentID = document.id
        let filePath = document.filePath
        let enabled = !(pendingSmartCropRequests[documentID]?.enabled ?? document.smartCropEnabled)
        let token = UUID()
        pendingSmartCropRequests[documentID] = (token, enabled)

        // Preserve accepted toggles while the store serializes field-only writes.
        // A second click before persistence completes toggles the pending intent,
        // never a stale whole-document snapshot or an uncommitted scroll position.
        Task { @MainActor [weak self, weak store] in
            guard let store, self?.pendingSmartCropRequests[documentID]?.token == token else { return }
            let saved = await store.updateDocumentSmartCrop(documentID: documentID, enabled: enabled)
            guard let self, self.pendingSmartCropRequests[documentID]?.token == token else { return }
            self.pendingSmartCropRequests.removeValue(forKey: documentID)
            guard saved,
                  let current = store.activeDocument, current.id == documentID,
                  current.filePath == filePath, current.format == .pdf, !current.isTrashed,
                  current.smartCropEnabled == enabled else { return }
            self.applySmartCropAndMargins(for: current, in: store)
            store.showToast(enabled ? "已开启智能裁边" : "已恢复原始页边距")
        }
    }

    public func setMarginExpansion(_ expansion: PageMarginExpansion, in store: MarginWorkspaceStore) {
        guard let doc = store.activeDocument, !doc.isTrashed else { return }
        self.marginExpansion = expansion
        let session = ReaderAnnotationSessionController.shared
        session.setMarginExpansion(expansion, documentID: doc.id)
        if session.activeMarginExpansion != expansion { session.activeMarginExpansion = expansion }
        applySmartCropAndMargins(for: doc, in: store)
        store.showToast("页边留白：\(expansion.displayTitle)")
    }

    public func applySmartCropAndMargins(for doc: MarginDocument, in store: MarginWorkspaceStore) {
        guard doc.format == .pdf, store.activeDocument?.id == doc.id,
              store.activeDocument?.filePath == doc.filePath,
              let pdfView = mountedPrimaryPDFView(in: store),
              let pdfDoc = pdfView.document else { return }
        let center = store.activePageIndex
        SmartCropEngine.shared.applyConfiguration(
            to: pdfDoc,
            filePath: doc.filePath,
            smartCropEnabled: doc.smartCropEnabled,
            marginExpansion: ReaderAnnotationSessionController.shared.marginExpansion(for: doc.id),
            aroundPage: center
        ) { [weak pdfView, weak pdfDoc] in
            guard let pdfView, let pdfDoc, pdfView.document === pdfDoc else { return }
            pdfView.layoutDocumentView()
            (pdfView as? MarginInteractivePDFView)?.applyWidthFitIfNeeded()
            if pdfView.autoScales {
                pdfView.autoScales = true
            }
            pdfView.needsDisplay = true
        }
    }

    // MARK: - In-Document Search (`⌘F` + `⌘G` / `⇧⌘G`)

    /// Explicit queries reveal their first result. Rebuilding results after a tab
    /// switch or PDF mount must preserve the restored reading/history destination.
    public func performFind(
        query: String, in store: MarginWorkspaceStore, navigateToFirstMatch: Bool = true
    ) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document = store.activeDocument, !trimmed.isEmpty else {
            clearFind()
            return
        }
        if let identity = activeFindIdentity, isFinding,
           identity.query == trimmed, isCurrentFind(identity, in: store) {
            if navigateToFirstMatch { shouldNavigateToFirstFindMatch = true }
            return
        }

        invalidateFindRequests()
        shouldNavigateToFirstFindMatch = navigateToFirstMatch
        if document.format == .pdf {
            guard let pdfView = mountedPrimaryPDFView(in: store), let pdfDocument = pdfView.readerSourceDocument else {
                if isFinding { isFinding = false }
                return
            }
            searchedPDFView = pdfView
            searchedPDFDocument = pdfDocument
        }
        let identity = ReaderFindIdentity(
            generation: findGeneration, documentID: document.id,
            filePath: document.filePath, format: document.format, query: trimmed
        )
        activeFindIdentity = identity
        findStore = store
        if !isFinding { isFinding = true }

        findDebounceTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            guard !Task.isCancelled, let self, self.activeFindIdentity == identity else { return }
            self.findDebounceTask = nil
            self.pendingFindReady = true
            self.startPendingFindIfNeeded()
        }
    }

    /// Cancellation keeps the active handle until it actually finishes. A new query
    /// replaces one pending value instead of enqueueing another noncancellable read.
    private func startPendingFindIfNeeded() {
        guard pendingFindReady, findWorkerTask == nil,
              let identity = activeFindIdentity, let store = findStore else { return }
        guard isCurrentFind(identity, in: store) else {
            clearFind()
            return
        }
        pendingFindReady = false
        inFlightFindGeneration = identity.generation
        let database = store.database
        findWorkerTask = Task { @MainActor [weak self, weak store] in
            var result: ReaderFindResult?
            do {
                result = try await ReaderFindWorker.shared.search(identity, database: database)
                try Task.checkCancellation()
            } catch is CancellationError {
                result = nil
            } catch {
                result = ReaderFindResult(failureMessage: error.localizedDescription)
            }
            guard let self, self.inFlightFindGeneration == identity.generation else { return }
            self.findWorkerTask = nil
            self.inFlightFindGeneration = nil
            if !Task.isCancelled, let result, let store, self.isCurrentFind(identity, in: store) {
                self.applyFindResult(result, identity: identity, in: store)
            } else if self.activeFindIdentity == identity {
                self.clearFind()
            }
            self.startPendingFindIfNeeded()
        }
    }

    private func isCurrentFind(_ identity: ReaderFindIdentity, in store: MarginWorkspaceStore) -> Bool {
        guard activeFindIdentity == identity, identity.generation == findGeneration,
              let document = store.activeDocument,
              document.id == identity.documentID, document.filePath == identity.filePath,
              document.format == identity.format else { return false }
        if identity.format == .pdf {
            guard let pdfView = searchedPDFView, let pdfDocument = searchedPDFDocument,
                  mountedPrimaryPDFView(in: store) === pdfView,
                  pdfView.readerSourceDocument === pdfDocument else { return false }
        }
        return true
    }

    private func applyFindResult(
        _ result: ReaderFindResult, identity: ReaderFindIdentity, in store: MarginWorkspaceStore
    ) {
        guard isCurrentFind(identity, in: store) else { return }
        if identity.format == .pdf, let pageCount = result.pageCount,
           searchedPDFDocument?.pageCount != pageCount {
            clearFind()
            findFailureMessage = "文档已变化，请重新搜索"
            return
        }
        currentPDFMatches = result.pdfMatches
        currentNonPDFMatchPages = result.sectionPages
        nonPDFPageCountHint = identity.format == .epub ? result.pageCount : nil
        let count = identity.format == .pdf ? currentPDFMatches.count : currentNonPDFMatchPages.count
        if findMatchCount != count { findMatchCount = count }
        let resultIndex: Int
        if !shouldNavigateToFirstFindMatch, count > 0 {
            let currentPage = max(0, store.activePageIndex)
            // PDF hits follow page traversal. EPUB follows spine order, and index fallback pages are sorted.
            if identity.format == .pdf {
                resultIndex = readerFindRestorationIndex(in: currentPDFMatches, nearestTo: currentPage, pageIndex: \.pageIndex) ?? 0
            } else {
                resultIndex = readerFindRestorationIndex(in: currentNonPDFMatchPages, nearestTo: currentPage, pageIndex: \.self) ?? 0
            }
        } else {
            resultIndex = 0
        }
        if currentFindMatchIndex != resultIndex { currentFindMatchIndex = resultIndex }
        if findResultLimitReached != result.reachedLimit { findResultLimitReached = result.reachedLimit }
        if findFailureMessage != result.failureMessage { findFailureMessage = result.failureMessage }
        if isFinding { isFinding = false }
        guard count > 0, result.failureMessage == nil, shouldNavigateToFirstFindMatch else { return }
        if identity.format == .pdf {
            focusCurrentPDFMatch(in: store)
        } else if let page = currentNonPDFMatchPages.first {
            focusCurrentNonPDFMatch(pageIndex: page, query: identity.query, in: store)
        }
    }

    public func findNext(in store: MarginWorkspaceStore) {
        guard let identity = activeFindIdentity, isCurrentFind(identity, in: store) else {
            clearFind()
            return
        }
        guard findMatchCount > 0 else { return }
        currentFindMatchIndex = (currentFindMatchIndex + 1) % findMatchCount
        if identity.format == .pdf {
            focusCurrentPDFMatch(in: store)
        } else if currentNonPDFMatchPages.indices.contains(currentFindMatchIndex) {
            focusCurrentNonPDFMatch(
                pageIndex: currentNonPDFMatchPages[currentFindMatchIndex], query: identity.query, in: store
            )
        }
    }

    public func findPrevious(in store: MarginWorkspaceStore) {
        guard let identity = activeFindIdentity, isCurrentFind(identity, in: store) else {
            clearFind()
            return
        }
        guard findMatchCount > 0 else { return }
        currentFindMatchIndex = (currentFindMatchIndex - 1 + findMatchCount) % findMatchCount
        if identity.format == .pdf {
            focusCurrentPDFMatch(in: store)
        } else if currentNonPDFMatchPages.indices.contains(currentFindMatchIndex) {
            focusCurrentNonPDFMatch(
                pageIndex: currentNonPDFMatchPages[currentFindMatchIndex], query: identity.query, in: store
            )
        }
    }

    private func focusCurrentNonPDFMatch(pageIndex: Int, query: String, in store: MarginWorkspaceStore) {
        guard let identity = activeFindIdentity, isCurrentFind(identity, in: store),
              let document = store.activeDocument else { return }
        jumpToPage(pageIndex, in: store)
        store.latestPulseJump = PulseJumpRequest(
            studySetID: store.isDocumentReaderVisible ? nil : store.activeStudySet?.id,
            documentID: document.id,
            pageIndex: store.activePageIndex, searchKeyword: query.isEmpty ? nil : query
        )
    }

    private func invalidateFindRequests() {
        findGeneration &+= 1
        findDebounceTask?.cancel()
        findDebounceTask = nil
        findWorkerTask?.cancel()
        pendingFindReady = false
        shouldNavigateToFirstFindMatch = true
        activeFindIdentity = nil
        findStore = nil
        currentPDFMatches.removeAll()
        currentNonPDFMatchPages.removeAll()
        nonPDFPageCountHint = nil
        if findMatchCount != 0 { findMatchCount = 0 }
        if currentFindMatchIndex != 0 { currentFindMatchIndex = 0 }
        if findResultLimitReached { findResultLimitReached = false }
        if findFailureMessage != nil { findFailureMessage = nil }
        if let pdfView = searchedPDFView {
            pdfView.highlightedSelections = nil
            pdfView.clearSelection()
        }
        if let pdfView = primaryPDFView, pdfView !== searchedPDFView,
           !(pdfView.highlightedSelections?.isEmpty ?? true) {
            pdfView.highlightedSelections = nil
        }
        searchedPDFView = nil
        searchedPDFDocument = nil
    }

    public func clearFind() {
        invalidateFindRequests()
        if isFinding { isFinding = false }
    }

    private func selection(
        for match: ReaderPDFTextMatch, in document: PDFDocument, query: String
    ) -> PDFSelection? {
        guard case .nativeRange(let range) = match.location,
              match.pageIndex >= 0, match.pageIndex < document.pageCount,
              range.location != NSNotFound, range.location >= 0, range.length > 0,
              let page = document.page(at: match.pageIndex) else { return nil }
        let textLength = page.numberOfCharacters
        guard range.location <= textLength,
              range.length <= textLength - range.location,
              let selection = page.selection(for: range),
              let text = selection.string,
              text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil else { return nil }
        return selection
    }

    private func focusCurrentPDFMatch(in store: MarginWorkspaceStore) {
        guard let identity = activeFindIdentity, isCurrentFind(identity, in: store),
              let pdfView = searchedPDFView, let pdfDocument = searchedPDFDocument,
              currentPDFMatches.indices.contains(currentFindMatchIndex) else {
            clearFind()
            return
        }
        let match = currentPDFMatches[currentFindMatchIndex]
        if pdfView.readerFolds != nil {
            let hit = selection(for: match, in: pdfDocument, query: identity.query)
            let rect = hit?.pages.first.flatMap { hit?.bounds(for: $0) }
            if store.activePageIndex != match.pageIndex, !suppressHistoryRecording {
                store.recordReadingJump(fromDocID: identity.documentID, fromPage: store.activePageIndex)
            }
            store.updateDocumentProgress(documentID: identity.documentID, pageIndex: match.pageIndex)
            store.latestPulseJump = PulseJumpRequest(studySetID: store.activeStudySet?.id, documentID: identity.documentID,
                pageIndex: match.pageIndex, highlightRect: rect.map { CodableRect($0) }, searchKeyword: identity.query)
            return
        }
        if match.isOCRPage {
            guard match.pageIndex >= 0, match.pageIndex < pdfDocument.pageCount,
                  let page = pdfDocument.page(at: match.pageIndex) else {
                clearFind()
                findFailureMessage = "文档页数已变化，请重新搜索"
                return
            }
            if match.pageIndex != store.activePageIndex, !suppressHistoryRecording {
                store.recordReadingJump(fromDocID: identity.documentID, fromPage: store.activePageIndex)
            }
            pdfView.highlightedSelections = nil
            pdfView.clearSelection()
            pdfView.go(to: page)
            store.updateDocumentProgress(documentID: identity.documentID, pageIndex: match.pageIndex)
            let bounds = page.bounds(for: .cropBox)
            if bounds.width > 0, bounds.height > 0 {
                // The whole page is the reliable location for persisted OCR text.
                // Never pass an OCR string range into PDFPage.selection(for:).
                primaryPulseOverlay?.triggerPulse(
                    pageIndex: match.pageIndex,
                    pdfRect: bounds.insetBy(dx: min(12, bounds.width * 0.05), dy: min(12, bounds.height * 0.05)),
                    colorIndex: 8
                )
            }
            return
        }
        guard let targetSelection = selection(for: match, in: pdfDocument, query: identity.query),
              let page = targetSelection.pages.first, page.document === pdfDocument else {
            clearFind()
            findFailureMessage = "文档文本已变化，请重新搜索"
            return
        }

        targetSelection.color = MarginTokens.swatch(8).base.withOpacity(0.62).nsColor
        var highlights = [targetSelection]
        let lower = max(0, currentFindMatchIndex - ReaderFindLimits.highlightedMatches / 2)
        let upper = min(currentPDFMatches.count, lower + ReaderFindLimits.highlightedMatches)
        for index in lower..<upper where index != currentFindMatchIndex {
            let nearby = currentPDFMatches[index]
            // A descriptor limit alone could touch 128 cold pages. Reconstruct only this page.
            guard nearby.pageIndex == match.pageIndex,
                  let selection = selection(for: nearby, in: pdfDocument, query: identity.query) else { continue }
            selection.color = MarginTokens.swatch(0).base.withOpacity(0.42).nsColor
            highlights.append(selection)
        }
        // Record before PDFKit publishes its synchronous page-change notification.
        // Same-page matches are one reading location and must not fill the history.
        if match.pageIndex != store.activePageIndex, !suppressHistoryRecording {
            store.recordReadingJump(fromDocID: identity.documentID, fromPage: store.activePageIndex)
        }
        pdfView.highlightedSelections = highlights
        pdfView.go(to: targetSelection)
        pdfView.setCurrentSelection(targetSelection, animate: true)
        store.updateDocumentProgress(documentID: identity.documentID, pageIndex: match.pageIndex)
        primaryPulseOverlay?.triggerPulse(
            pageIndex: match.pageIndex, pdfRect: targetSelection.bounds(for: page), colorIndex: 8
        )
    }

    // MARK: - Bidirectional Source Jump & 120Hz Pulse Execution (`PulseJumpRequest`)

    private func rememberConsumedPulse(_ id: UUID) {
        if consumedPulseJumpIDs.insert(id).inserted {
            consumedPulseJumpOrder.append(id)
            if consumedPulseJumpOrder.count > 128 {
                consumedPulseJumpIDs.remove(consumedPulseJumpOrder.removeFirst())
            }
        }
        if pendingPulseJump?.id == id { pendingPulseJump = nil }
    }

    public func handlePulseJump(_ request: PulseJumpRequest, in store: MarginWorkspaceStore) {
        guard !consumedPulseJumpIDs.contains(request.id) else { return }
        guard abs(request.timestamp.timeIntervalSinceNow) < 5.0 else {
            rememberConsumedPulse(request.id)
            return
        }
        // A study-scoped pulse must not survive a transition to standalone reading.
        if let studySetID = request.studySetID,
           store.activeStudySet?.id != studySetID {
            rememberConsumedPulse(request.id)
            return
        }
        if let latest = store.latestPulseJump, latest.id != request.id,
           latest.timestamp > request.timestamp {
            rememberConsumedPulse(request.id)
            return
        }
        if let pending = pendingPulseJump, pending.id != request.id,
           pending.timestamp > request.timestamp {
            rememberConsumedPulse(request.id)
            return
        }
        // A newly accepted request supersedes an older deferred request.
        if pendingPulseJump?.id != request.id { pendingPulseJump = nil }

        guard let activeDoc = store.activeDocument, activeDoc.id == request.documentID else {
            pendingPulseJump = request
            return
        }
        guard activeDoc.format == .pdf else {
            // Non-PDF readers consume the same request in their own native view.
            if pendingPulseJump?.id == request.id { pendingPulseJump = nil }
            return
        }
        guard let pdfView = mountedPrimaryPDFView(in: store), let pdfDoc = pdfView.readerSourceDocument else {
            pendingPulseJump = request
            return
        }
        // An invalid page in an already loaded PDF is terminal, not a mount retry.
        guard request.pageIndex >= 0, request.pageIndex < pdfDoc.pageCount,
              let sourcePage = pdfDoc.page(at: request.pageIndex) else {
            rememberConsumedPulse(request.id)
            return
        }
        guard pdfView.window != nil, pdfView.bounds.width > 10, pdfView.bounds.height > 10,
              let pulseOverlay = primaryPulseOverlay, pulseOverlay.window != nil else {
            pendingPulseJump = request
            return
        }
        let mediaBounds = SmartCropEngine.shared.originalMediaBox(for: sourcePage)
        var resolvedRect = request.highlightRect.flatMap { ReaderPDFGeometry.resolvedHighlight($0, mediaBounds: mediaBounds) }
        if resolvedRect == nil, let keyword = request.searchKeyword, !keyword.isEmpty, let pageText = sourcePage.string {
            let range = (pageText as NSString).range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive])
            if range.location != NSNotFound, range.length > 0, let selection = sourcePage.selection(for: range) {
                resolvedRect = selection.bounds(for: sourcePage)
            }
        }
        if let folds = pdfView.readerFolds,
           resolvedRect != nil || request.searchKeyword != nil || request.excerptID != nil || request.nodeID != nil || request.viewportAnchor != nil {
            let focus = resolvedRect ?? request.viewportAnchor.map { CGRect(x: $0.x, y: $0.y, width: 1, height: 1) }
            let hidden = folds.foldsHiding(pageIndex: request.pageIndex, sourceRect: focus)
                .subtracting(store.previewedPDFReadingFolds)
            if !hidden.isEmpty {
                pendingPulseJump = request
                store.previewedPDFReadingFolds.formUnion(hidden)
                return
            }
        }
        guard let targetPage = pdfView.readerPage(at: request.pageIndex, containing: resolvedRect)
                ?? pdfView.readerPage(at: request.pageIndex) else { return }
        rememberConsumedPulse(request.id)

        if let anchor = request.viewportAnchor, anchor.kind == "pdf" {
            if let native = pdfView as? MarginInteractivePDFView {
                native.restoreViewportLocation(anchor, on: targetPage)
            } else {
                pdfView.autoScales = false
                pdfView.scaleFactor = CGFloat(ReaderZoomLimits.clamp(anchor.zoom))
                pdfView.go(to: PDFDestination(page: targetPage, at: CGPoint(x: anchor.x, y: anchor.y)))
            }
            return
        }

        if request.highlightRect == nil,
           request.searchKeyword?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
           request.excerptID == nil, request.nodeID == nil {
            if let native = pdfView as? MarginInteractivePDFView {
                native.goToVisualPageStart(targetPage)
            } else {
                pdfView.go(to: targetPage)
            }
            return
        }

        let cropBounds = pdfView.readerSourceCrop(for: targetPage)

        let safeBounds = ReaderPDFGeometry.isUsable(cropBounds) ? cropBounds : mediaBounds
        guard let focusRect = ReaderPDFGeometry.focusRect(resolvedRect, within: safeBounds) else { return }

        let destPoint = ReaderPDFGeometry.destination(for: focusRect, within: safeBounds)
        let destination = PDFDestination(page: targetPage, at: destPoint)
        pdfView.go(to: destination)

        // Resolve color index from linked excerpt or node
        var colorIdx = store.activeColorIndex
        if let exID = request.excerptID, let ex = store.excerpts.first(where: { $0.id == exID }) {
            colorIdx = ex.colorIndex
        } else if let nID = request.nodeID, let node = store.nodes.first(where: { $0.id == nID }) {
            colorIdx = node.colorIndex
        }

        primaryPulseOverlay?.triggerPulse(
            pageIndex: request.pageIndex,
            pdfRect: focusRect,
            colorIndex: colorIdx
        )
    }
}
