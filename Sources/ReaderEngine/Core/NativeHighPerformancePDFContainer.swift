import SwiftUI
import AppKit
import Combine
import PDFKit
import MarginCore

// MARK: - High-Performance 120Hz AppKit PDFView + Interactive Excerpt/Ink/Pulse Host

struct NativeHighPerformancePDFContainer: NSViewRepresentable {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: ReaderCoreController
    @ObservedObject var annotationSession = ReaderAnnotationSessionController.shared
    let document: MarginDocument
    let isPrimary: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, controller: controller, document: document, isPrimary: isPrimary)
    }

    func makeNSView(context: Context) -> PDFHostWrapperNSView {
        let host = PDFHostWrapperNSView()
        let pdfView = MarginInteractivePDFView()
        pdfView.minScaleFactor = CGFloat(ReaderZoomLimits.range.lowerBound)
        pdfView.maxScaleFactor = CGFloat(ReaderZoomLimits.range.upperBound)
        pdfView.autoScales = false
        pdfView.displayMode = switch store.readerDisplayMode {
        case .continuous: store.readerTwoPageContinuous ? .twoUpContinuous : .singlePageContinuous
        case .singlePage: .singlePage
        case .twoPage: .twoUp
        }
        pdfView.displayDirection = store.readerDisplayMode == .continuous ? .vertical : .horizontal
        pdfView.displaysPageBreaks = true
        // Official macOS screenshots show edge-to-edge paper directly below tabs.
        // The document supplies its own margins; the host must not add a gray frame.
        pdfView.pageBreakMargins = NSEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        pdfView.displayBox = .cropBox
        pdfView.interpolationQuality = .high
        pdfView.coordinator = context.coordinator
        pdfView.installExtendedNotePress()

        let pulseView = PDFPulseOverlayNSView()
        pulseView.pdfView = pdfView
        pulseView.isHidden = true

        host.install(pdfView: pdfView, pulseOverlay: pulseView)
        let primaryFlag = isPrimary
        host.onRefreshThemeFilters = { [weak coordinator = context.coordinator, weak pdfView, weak host] in
            guard let coordinator, let pdfView, let host else { return }
            PDFThemeFilterPipeline.apply(
                theme: coordinator.store.theme,
                preserveImageColors: coordinator.store.darkModePreserveImageColors,
                to: pdfView,
                filterHostView: host
            )
        }
        host.onMoveToWindow = { [weak coordinator = context.coordinator, weak pdfView, weak pulseView, weak host] win in
            guard win != nil, let coordinator, coordinator.representsRequestedDocument,
                  let controller = coordinator.controller, let pdfView, let pulseView else { return }
            controller.registerMountedPDFView(pdfView, pulseOverlay: pulseView, isPrimary: primaryFlag)
            if let host {
                PDFThemeFilterPipeline.apply(
                    theme: coordinator.store.theme,
                    preserveImageColors: coordinator.store.darkModePreserveImageColors,
                    to: pdfView,
                    filterHostView: host
                )
            }
            if primaryFlag {
                DispatchQueue.main.async { [weak coordinator, weak pdfView, weak host] in
                    guard let coordinator, let pdfView, let host,
                          coordinator.isCurrentMount(pdfView) else { return }
                    PDFThemeFilterPipeline.apply(
                        theme: coordinator.store.theme,
                        preserveImageColors: coordinator.store.darkModePreserveImageColors,
                        to: pdfView,
                        filterHostView: host
                    )
                }
                coordinator.schedulePendingPulseReplay(for: pdfView)
            }
            if coordinator.loadedFilePath != coordinator.document.filePath || pdfView.document == nil {
                coordinator.requestSourceProbe(for: pdfView, debounce: false)
            }
        }

        if context.coordinator.representsRequestedDocument {
            controller.registerMountedPDFView(pdfView, pulseOverlay: pulseView, isPrimary: isPrimary)
            if isPrimary {
                Self.installPrimaryPDFScrollHandler(pdfView: pdfView, coordinator: context.coordinator)
            }
        }
        context.coordinator.bindNotifications(to: pdfView)
        return host
    }

    private static func openUnlockedPDFDocument(
        primaryURL: URL,
        fallbackOriginalPath: String?
    ) -> (document: PDFDocument?, failureReason: String?) {
        func tryOpen(_ url: URL) -> (document: PDFDocument?, failureReason: String?) {
            let fm = FileManager.default
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                return (nil, "找不到 PDF 文件（文件可能已被移动或删除）。")
            }
            if isDir.boolValue {
                return (nil, "该路径是一个文件夹，无法作为 PDF 打开。")
            }
            guard let pdf = MarginThemedPDFDocument(url: url) else {
                return (nil, "无法解析该 PDF 文件（文件可能已损坏或格式不受支持）。")
            }
            PDFThemeFilterPipeline.installThemedPages(on: pdf)
            if pdf.isLocked {
                _ = pdf.unlock(withPassword: "")
            }
            if pdf.isLocked {
                return (nil, "该 PDF 已加密，需要密码才能查看。")
            }
            guard pdf.pageCount > 0 else {
                return (nil, "该 PDF 文档不包含任何页面（0 页）。")
            }
            return (pdf, nil)
        }

        let primary = tryOpen(primaryURL)
        if primary.document != nil { return primary }

        if let origPath = fallbackOriginalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !origPath.isEmpty,
           URL(fileURLWithPath: origPath).standardizedFileURL != primaryURL.standardizedFileURL {
            let fallback = tryOpen(URL(fileURLWithPath: origPath))
            if fallback.document != nil { return fallback }
        }
        return primary
    }

    private static func installPrimaryPDFScrollHandler(
        pdfView: MarginInteractivePDFView,
        coordinator: Coordinator
    ) {
        MarginLiveTelemetryBridge.shared.registerScrollHandler { [weak pdfView, weak coordinator] req in
            guard let pdfView, let coordinator, coordinator.isCurrentMount(pdfView),
                  let pdfDoc = pdfView.document, pdfDoc.pageCount > 0 else { return false }

            PDFThemeFilterPipeline.noteInteractiveScroll(for: pdfDoc)
            (pdfView.superview as? PDFHostWrapperNSView)?.offscreenThemeMirror?.scheduleDeferredMirrorDisplay()

            if let targetPage = req.pageIndex ?? req.chapterIndex {
                let clamped = max(0, min(targetPage, pdfView.readerPageCount - 1))
                if let page = pdfView.readerPage(at: clamped) {
                    pdfView.goToVisualPageStart(page)
                    pdfView.syncPrimaryProgressAndTelemetry(force: true)
                    return true
                }
            }

            guard let scroll = pdfView.documentView?.enclosingScrollView,
                  let content = scroll.documentView else { return false }
            let vpH = scroll.contentView.bounds.height
            let minY = content.bounds.minY
            let maxScroll = max(0, content.bounds.height - vpH)
            let curRawY = scroll.contentView.bounds.origin.y - minY
            let curLogicalY = min(maxScroll, max(0, content.isFlipped ? curRawY : maxScroll - curRawY))

            var nextLogicalY = curLogicalY
            if let frac = req.fraction {
                nextLogicalY = min(maxScroll, max(0, maxScroll * CGFloat(min(1, max(0, frac)))))
            } else if let delta = req.deltaY {
                nextLogicalY = min(maxScroll, max(0, curLogicalY + CGFloat(delta)))
            } else if let dir = req.direction?.lowercased() {
                let step = max(120, vpH * 0.85)
                switch dir {
                case "down", "pagedown": nextLogicalY = min(maxScroll, curLogicalY + step)
                case "up", "pageup": nextLogicalY = max(0, curLogicalY - step)
                case "bottom", "end": nextLogicalY = maxScroll
                case "top", "home": nextLogicalY = 0
                default: break
                }
            }

            let targetRawY = minY + (content.isFlipped ? nextLogicalY : (maxScroll - nextLogicalY))
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: targetRawY))
            scroll.reflectScrolledClipView(scroll.contentView)
            pdfView.layoutDocumentView()
            pdfView.syncPrimaryProgressAndTelemetry(force: true)
            return true
        }
    }

    func updateNSView(_ host: PDFHostWrapperNSView, context: Context) {
        context.coordinator.store = store
        context.coordinator.controller = controller
        context.coordinator.document = document
        guard context.coordinator.representsRequestedDocument,
              let pdfView = host.pdfView else { return }

        if let pulseOverlay = host.pulseOverlay {
            controller.registerMountedPDFView(pdfView, pulseOverlay: pulseOverlay, isPrimary: isPrimary)
        }
        if isPrimary {
            Self.installPrimaryPDFScrollHandler(pdfView: pdfView, coordinator: context.coordinator)
        }

        context.coordinator.observeSourceUpdates(for: pdfView)

        let reloadGen = isPrimary ? controller.primaryPDFReloadGeneration : controller.secondaryPDFReloadGeneration
        if context.coordinator.lastReloadGeneration != reloadGen {
            context.coordinator.lastReloadGeneration = reloadGen
            context.coordinator.invalidateForExplicitReload()
        }

        // 1. Load only after a source preflight, including same-path byte replacements.
        let url = URL(fileURLWithPath: document.filePath)
        let allFolds = document.pdfReadingFolds ?? []
        let folds = allFolds.filter { !store.previewedPDFReadingFolds.contains($0.id) }
        let noteOwner = store.isDocumentReaderVisible ? "" : (store.activeStudySet?.id ?? "")
        let notes = store.pdfExtendedNotes.filter { $0.documentID == document.id && $0.studySetID == noteOwner }
        let placement = store.pdfExtendedPlacement
        let noteAnchor = context.coordinator.loadedFilePath == document.filePath && context.coordinator.loadedNotes != notes
            ? pdfView.noteReflowAnchor(from: context.coordinator.loadedNotes, to: notes) : nil
        host.extendedNotes.update(store: store, document: document, notes: notes, in: pdfView)
        if context.coordinator.loadedFilePath == document.filePath, context.coordinator.loadedFolds == folds,
           context.coordinator.loadedNotePlacement == placement, context.coordinator.loadedNotes != notes,
           pdfView.foldPresentation?.fitsContentChanges(from: context.coordinator.loadedNotes, to: notes) == true {
            context.coordinator.loadedNotes = notes
        }
        pdfView.foldEdges.update(previews: allFolds.filter { store.previewedPDFReadingFolds.contains($0.id) },
                                 pageCount: document.pageCount)
        if context.coordinator.loadedFilePath != document.filePath || context.coordinator.loadedFolds != folds
            || context.coordinator.loadedNotes != notes || context.coordinator.loadedNotePlacement != placement {
            guard let sourceRevision = context.coordinator.sourceRevisionForLoading(in: pdfView) else { return }
            let preparation = context.coordinator.prepareFolds(folds, notes: notes, placement: placement, url: url, revision: sourceRevision)
            guard preparation.ready else { return }
            pdfView.foldEdges.cancel()
            let changingFolds = context.coordinator.loadedFilePath == document.filePath &&
                (context.coordinator.loadedFolds != folds || context.coordinator.loadedNotes != notes || context.coordinator.loadedNotePlacement != placement)
            let manualZoom = changingFolds && !pdfView.fitsDocumentWidth ? pdfView.scaleFactor : nil
            let requestedStartPage = isPrimary ? store.activePageIndex : (store.readerPageIndex(for: document.id) ?? document.currentPage)
            let paperAnchor = changingFolds ? pdfView.currentDestination.flatMap { pdfView.readerFolds?.paperAnchor(at: $0) } : nil
            let readingPoint = changingFolds ? pdfView.currentDestination.flatMap { destination -> CGPoint? in
                guard let page = destination.page, pdfView.readerPageIndex(for: page) == requestedStartPage,
                      pdfView.readerFolds?.slot(for: page)?.isSource != false else { return nil }
                return destination.point
            } : nil
            context.coordinator.loadedFilePath = document.filePath
            context.coordinator.loadedFolds = folds
            context.coordinator.loadedNotePlacement = placement
            context.coordinator.loadedNotes = notes
            context.coordinator.appliedSmartCropEnabled = nil
            context.coordinator.appliedMarginExpansion = nil
            pdfView.foldPresentation = preparation.presentation
            let openedResult: (document: PDFDocument?, failureReason: String?) = {
                if let foldDoc = preparation.presentation?.output {
                    return (foldDoc, nil)
                }
                return Self.openUnlockedPDFDocument(primaryURL: url, fallbackOriginalPath: document.originalFilePath)
            }()
            if let loadedDoc = openedResult.document {
                let docIDForClear = document.id
                Task { @MainActor [weak controller] in
                    guard let controller else { return }
                    if isPrimary {
                        if controller.primaryPDFLoadError?.documentID == docIDForClear {
                            controller.primaryPDFLoadError = nil
                        }
                    } else if controller.secondaryPDFLoadError?.documentID == docIDForClear {
                        controller.secondaryPDFLoadError = nil
                    }
                }
                context.coordinator.isProgrammaticPageSync = true
                context.coordinator.isProgrammaticZoomSync = true
                pdfView.fitsDocumentWidth = true
                PDFThemeFilterPipeline.installThemedPages(
                    on: loadedDoc,
                    theme: store.theme,
                    preserveImageColors: store.darkModePreserveImageColors,
                    scaleFactor: pdfView.scaleFactor
                )
                pdfView.document = loadedDoc
                context.coordinator.schedulePageCountReconciliation(for: pdfView, loadedDocument: loadedDoc)
                if let manualZoom {
                    pdfView.beginManualZoom()
                    pdfView.scaleFactor = manualZoom
                    pdfView.layoutDocumentView()
                } else {
                    pdfView.fitDocumentToWidth()
                }
                let startPage = min(max(0, requestedStartPage), max(0, pdfView.readerPageCount - 1))
                if let noteAnchor, pdfView.restoreNoteReflow(noteAnchor) {
                    pdfView.pendingInitialPageIndex = nil
                    DispatchQueue.main.async { [weak pdfView] in
                        guard let pdfView, pdfView.document === loadedDoc else { return }
                        _ = pdfView.restoreNoteReflow(noteAnchor)
                    }
                } else if let paperAnchor, let destination = pdfView.readerFolds?.destination(for: paperAnchor) {
                    pdfView.pendingInitialPageIndex = nil
                    pdfView.go(to: destination)
                } else if let readingPoint, pdfView.bounds.width > 10, pdfView.bounds.height > 10,
                   let page = pdfView.readerPage(at: startPage, containing: CGRect(origin: readingPoint, size: CGSize(width: 1, height: 1))) {
                    pdfView.pendingInitialPageIndex = nil
                    pdfView.go(to: PDFDestination(page: page, at: readingPoint))
                } else if let p = pdfView.readerPage(at: startPage) {
                    if pdfView.bounds.width > 10 && pdfView.bounds.height > 10 {
                        pdfView.pendingInitialPageIndex = nil
                        pdfView.goToVisualPageStart(p)
                    } else {
                        pdfView.pendingInitialPageIndex = loadedDoc.index(for: p)
                    }
                } else {
                    pdfView.pendingInitialPageIndex = nil
                }
                context.coordinator.isProgrammaticZoomSync = false
                context.coordinator.isProgrammaticPageSync = false

                if isPrimary {
                    controller.mountedPrimaryFilePath = document.filePath
                    // Keep PDF auto-width-fit scale internal to PDFView so it never pollutes
                    // workspace-global `store.readerZoomScale` shared by EPUB/Markdown readers.
                    context.coordinator.lastSyncedStoreZoom = store.readerZoomScale
                    let loadedDocID = document.id
                    Task { @MainActor [weak controller, weak store] in
                        guard let controller, let store,
                              store.activeDocument?.id == loadedDocID else { return }
                        controller.clearActiveSelection()
                        // The page finder owns TOC loading; mounting must not rescan the PDF on the main actor.
                        if controller.isFindBarVisible {
                            let trimmedFind = controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedFind.isEmpty {
                                controller.performFind(query: trimmedFind, in: store, navigateToFirstMatch: false)
                            } else {
                                controller.clearFind()
                            }
                        } else {
                            controller.clearFind()
                        }
                    }
                }
                if isPrimary {
                    DispatchQueue.main.async { [weak pdfView] in
                        guard let pdfView, pdfView.document === loadedDoc, let coordinator = pdfView.coordinator else { return }
                        // Default opens follow PDFKit's dominant page. An explicitly requested page
                        // stays authoritative while its first deferred layout publishes geometry.
                        pdfView.syncPrimaryProgressAndTelemetry(force: true, updateProgress: coordinator.store.explicitReaderOpenID == nil)
                    }
                }
            } else {
                pdfView.pendingInitialPageIndex = nil
                if isPrimary { controller.mountedPrimaryFilePath = nil }
                pdfView.document = nil
                let docIDForErr = document.id
                let reasonText = openedResult.failureReason ?? "无法打开该 PDF 文件。"
                Task { @MainActor [weak controller] in
                    guard let controller else { return }
                    if isPrimary {
                        controller.primaryPDFLoadError = (docIDForErr, reasonText)
                    } else {
                        controller.secondaryPDFLoadError = (docIDForErr, reasonText)
                    }
                }
            }
            context.coordinator.didLoadSourceRevision(sourceRevision, in: pdfView)
            host.extendedNotes.scheduleFrameUpdate()
        }

        // 1b. Live SmartCrop & Margin Expansion Sync (from Tab Bar, `Aa` Popover, or Reader Menu)
        if let pdfDoc = pdfView.document, pdfView.foldPresentation == nil {
            let desiredExpansion = annotationSession.marginExpansion(for: document.id)
            if context.coordinator.appliedSmartCropEnabled != document.smartCropEnabled
                || context.coordinator.appliedMarginExpansion != desiredExpansion {
                let hadPriorConfig = context.coordinator.appliedSmartCropEnabled != nil
                context.coordinator.appliedSmartCropEnabled = document.smartCropEnabled
                context.coordinator.appliedMarginExpansion = desiredExpansion

                if document.smartCropEnabled || desiredExpansion.isActive || hadPriorConfig {
                    let centerPage = isPrimary ? store.activePageIndex : (store.readerPageIndex(for: document.id) ?? document.currentPage)
                    SmartCropEngine.shared.applyConfiguration(
                        to: pdfDoc,
                        filePath: document.filePath,
                        smartCropEnabled: document.smartCropEnabled,
                        marginExpansion: desiredExpansion,
                        aroundPage: centerPage
                    ) { [weak pdfView] in
                        guard let pdfView else { return }
                        pdfView.layoutDocumentView()
                        pdfView.applyWidthFitIfNeeded()
                        if pdfView.autoScales {
                            pdfView.autoScales = true
                        }
                        pdfView.needsDisplay = true
                    }
                    pdfView.layoutDocumentView()
                    pdfView.needsDisplay = true
                }
            }
        }

        // 1c. Live Bidirectional Zoom Sync (`Aa` Popover & `⌘+`/`⌘-`/`⌘9` -> `pdfView.scaleFactor`)
        if isPrimary, pdfView.document != nil {
            let targetZoom = ReaderZoomLimits.clamp(store.readerZoomScale)
            if abs(context.coordinator.lastSyncedStoreZoom - targetZoom) > 0.005 {
                if abs(Double(pdfView.scaleFactor) - targetZoom) > 0.008 {
                    context.coordinator.isProgrammaticZoomSync = true
                    context.coordinator.isProgrammaticPageSync = true
                    pdfView.applyAnchoredZoom(CGFloat(targetZoom), at: CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY))
                    context.coordinator.lastSyncedStoreZoom = Double(pdfView.scaleFactor)
                    context.coordinator.isProgrammaticPageSync = false
                    context.coordinator.isProgrammaticZoomSync = false
                } else {
                    context.coordinator.lastSyncedStoreZoom = Double(pdfView.scaleFactor)
                }
                // Programmatic zoom suppresses PDFViewScaleChanged; push fresh zoomScale to live telemetry immediately.
                pdfView.syncPrimaryProgressAndTelemetry(force: false, updateProgress: false)
            }
        }

        // Replay only while this native mount still represents the requested document.
        if isPrimary {
            context.coordinator.schedulePendingPulseReplay(for: pdfView)
        }

        // Two-page reading supports both horizontal paginated spread (.twoUp) and vertical continuous spread (.twoUpContinuous).
        let targetMode: PDFDisplayMode = switch store.readerDisplayMode {
        case .continuous: store.readerTwoPageContinuous ? .twoUpContinuous : .singlePageContinuous
        case .singlePage: .singlePage
        case .twoPage: .twoUp
        }
        let targetDirection: PDFDisplayDirection = store.readerDisplayMode == .continuous ? .vertical : .horizontal
        if pdfView.displayMode != targetMode || pdfView.displayDirection != targetDirection {
            let anchorDestination = pdfView.currentDestination
            let anchorPage = pdfView.currentPage
            let keepWidthFit = pdfView.fitsDocumentWidth
            let previousPageSync = context.coordinator.isProgrammaticPageSync
            let previousZoomSync = context.coordinator.isProgrammaticZoomSync
            context.coordinator.isProgrammaticPageSync = true
            context.coordinator.isProgrammaticZoomSync = true
            pdfView.displayDirection = targetDirection
            pdfView.displayMode = targetMode
            pdfView.layoutDocumentView()
            if keepWidthFit { pdfView.fitDocumentToWidth() }
            if let anchorDestination {
                pdfView.go(to: anchorDestination)
            } else if let anchorPage {
                pdfView.go(to: anchorPage)
            }
            context.coordinator.isProgrammaticPageSync = previousPageSync
            context.coordinator.isProgrammaticZoomSync = previousZoomSync
        }

        // 3. Apply <1ms GPU 5-Theme Filter Pipeline (also installs/updates MarginThemedPDFDocumentDelegate)
        PDFThemeFilterPipeline.apply(
            theme: store.theme,
            preserveImageColors: store.darkModePreserveImageColors,
            to: pdfView,
            filterHostView: host
        )
        host.pageGuides?.needsDisplay = true

        // 4. Sync Active Page when changed externally (e.g. TOC click, CLI jump, Thumbnail click)
        let requestedSecondaryPage = store.readerPageIndex(for: document.id) ?? document.currentPage
        if isPrimary, let currentPDFPage = pdfView.currentPage {
            if !pdfView.readerPage(currentPDFPage, represents: store.activePageIndex),
               let targetPage = pdfView.readerPage(at: store.activePageIndex) {
                context.coordinator.isProgrammaticPageSync = true
                pdfView.goToVisualPageStart(targetPage)
                context.coordinator.isProgrammaticPageSync = false
                // PDFKit's synchronous bounds notifications were suppressed during this jump.
                pdfView.syncPrimaryProgressAndTelemetry(force: false, updateProgress: false)
                let session = ReaderAnnotationSessionController.shared
                if let pending = session.pendingSelection, pending.documentID == document.id {
                    if !pdfView.isSelectionVisibleInViewport(pageIndex: pending.pageIndex, rects: pending.pageRects) {
                        session.pendingSelection = nil
                        if !pdfView.hasVisibleCurrentSelection {
                            pdfView.clearSelection()
                        }
                    }
                }
                if pdfView.currentSelection != nil && !pdfView.hasVisibleCurrentSelection {
                    pdfView.clearSelection()
                }
            }
        } else if !isPrimary, let currentPDFPage = pdfView.currentPage {
            if !pdfView.readerPage(currentPDFPage, represents: requestedSecondaryPage),
               let targetPage = pdfView.readerPage(at: requestedSecondaryPage) {
                context.coordinator.isProgrammaticPageSync = true
                pdfView.goToVisualPageStart(targetPage)
                context.coordinator.isProgrammaticPageSync = false
            }
        }

        // 5. Push live excerpts & annotations snapshot into interactive overlay for 120Hz vector drawing
        let session = ReaderAnnotationSessionController.shared
        pdfView.syncOverlayData(
            documentID: document.id,
            excerpts: store.excerpts,
            annotations: store.annotations,
            inkLayers: store.readerInkLayers(for: document.id),
            recallMaskEnabled: store.recallMaskEnabled,
            revealedMaskIDs: controller.revealedRecallExcerptIDs,
            toolMode: store.readerToolMode,
            activeColorIndex: store.activeColorIndex,
            theme: store.theme,
            preserveImageColors: store.darkModePreserveImageColors,
            excerptFillStyle: session.excerptFillStyle,
            activeMarginExpansion: annotationSession.marginExpansion(for: document.id),
            externalOverlayActive: ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay != nil
        )
        host.offscreenThemeMirror?.updatePaperBrightness(store.readerBrightness)
        host.offscreenThemeMirror?.scheduleDeferredMirrorDisplay(immediate: store.readerBrightness < 0.999)
        context.coordinator.observeViewportChanges(in: pdfView)
    }

    static func dismantleNSView(_ nsView: PDFHostWrapperNSView, coordinator: Coordinator) {
        coordinator.unbindNotifications()
        nsView.offscreenThemeMirror?.stopObservingDimming()
        nsView.pulseOverlay?.stopPulse()
        nsView.onMoveToWindow = nil
        nsView.onRefreshThemeFilters = nil
        if let pdfView = nsView.pdfView {
            NSObject.cancelPreviousPerformRequests(withTarget: pdfView)
            pdfView.clearSelection()
            pdfView.document = nil
            NSObject.cancelPreviousPerformRequests(withTarget: pdfView)
        }
        if let ctrl = coordinator.controller, let pdfView = nsView.pdfView {
            if coordinator.isPrimary {
                let wasMountedPrimary = (ctrl.primaryPDFView === pdfView)
                if wasMountedPrimary {
                    ctrl.primaryPDFView = nil
                    ctrl.primaryPulseOverlay = nil
                    ctrl.mountedPrimaryFilePath = nil
                    MarginLiveTelemetryBridge.shared.registerScrollHandler(nil)
                }
                let departingDocumentID = coordinator.document.id
                Task { @MainActor [weak ctrl, weak store = coordinator.store] in
                    guard wasMountedPrimary, let ctrl, ctrl.primaryPDFView == nil else { return }
                    // A replacement reader may already own the controller by the next turn.
                    if store?.activeDocument?.id == departingDocumentID {
                        ctrl.clearActiveSelection()
                    }
                    ctrl.pdfViewReadyGeneration &+= 1
                }
            } else if ctrl.secondaryPDFView === pdfView {
                ctrl.secondaryPDFView = nil
                Task { @MainActor [weak ctrl] in
                    guard let ctrl, ctrl.secondaryPDFView == nil else { return }
                    ctrl.pdfViewReadyGeneration &+= 1
                }
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject {
        var store: MarginWorkspaceStore
        weak var controller: ReaderCoreController?
        var document: MarginDocument
        let isPrimary: Bool
        var loadedFilePath: String?
        var lastReloadGeneration: Int = 0
        var loadedFolds: [PDFReadingFold] = []
        var loadedNotes: [PDFExtendedNote] = []
        var loadedNotePlacement = PDFExtendedNotePlacement()
        private struct FoldInput: Equatable {
            let url: URL
            let revision: ReaderDocumentSourceRevision
            let folds: [PDFReadingFold]
            let notes: [PDFExtendedNote]
            let placement: PDFExtendedNotePlacement
        }
        private var foldInput: FoldInput?
        private var foldResult: ReaderPDFFoldPresentation?
        private var foldTask: Task<Void, Never>?
        var appliedSmartCropEnabled: Bool?
        var appliedMarginExpansion: PageMarginExpansion?
        var lastSyncedStoreZoom: Double = 1.0
        var isProgrammaticPageSync: Bool = false
        var isProgrammaticZoomSync: Bool = false
        private var observers: [NSObjectProtocol] = []
        private weak var observedViewportClip: NSClipView?
        private var viewportObserver: NSObjectProtocol?
        private var zoomPublication: DispatchWorkItem?
        private var scheduledPulseJumpID: UUID?
        private var sourceMetadataSubscription: AnyCancellable?
        private weak var observedMetadataStore: MarginWorkspaceStore?
        private var sourceProbeTask: Task<Void, Never>?
        private var sourceProbeGeneration: UInt64 = 0
        private var sourceProbeDocumentID: String?
        private var sourceProbeFilePath: String?
        private var sourceProbeAgain = false
        private var virtualSourceWarning: String?
        private var notificationsAreBound = false
        private var loadedSourceRevision: ReaderDocumentSourceRevision?
        private var preparedSource: (
            documentID: String, filePath: String, revision: ReaderDocumentSourceRevision
        )?

        init(store: MarginWorkspaceStore, controller: ReaderCoreController, document: MarginDocument, isPrimary: Bool) {
            self.store = store
            self.controller = controller
            self.document = document
            self.isPrimary = isPrimary
        }

        /// Only the existing offscreen renderer needs a synchronous first mount.
        /// Live readers never stat their source from updateNSView or layout.
        private var requiresSynchronousSourcePreparation: Bool {
            ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] == "1"
                || NSApp?.activationPolicy() == .prohibited
        }

        func prepareFolds(_ folds: [PDFReadingFold], notes: [PDFExtendedNote], placement: PDFExtendedNotePlacement, url: URL, revision: ReaderDocumentSourceRevision)
            -> (ready: Bool, presentation: ReaderPDFFoldPresentation?) {
            let input = FoldInput(url: url, revision: revision, folds: folds, notes: notes, placement: placement)
            if input == foldInput { return (foldTask == nil, foldResult) }
            foldTask?.cancel()
            foldTask = nil
            foldInput = input
            foldResult = nil
            guard !folds.isEmpty || !notes.isEmpty || placement.opensMargin else { return (true, nil) }
            if requiresSynchronousSourcePreparation {
                foldResult = ReaderPDFFoldPresentation(url: url, folds: folds, notes: notes, placement: placement)
                return (true, foldResult)
            }
            let worker = Task.detached(priority: .userInitiated) { ReaderPDFFoldPresentation(url: url, folds: folds, notes: notes, placement: placement) }
            foldTask = Task { @MainActor [weak self] in
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self, self.foldInput == input else { return }
                self.foldResult = result
                self.foldTask = nil
                if result == nil { self.store.showToast("无法显示折叠书页，已打开完整文档") }
                self.store.objectWillChange.send()
            }
            return (false, nil)
        }

        func observeSourceUpdates(for pdfView: PDFView) {
            guard observedMetadataStore !== store else { return }
            sourceMetadataSubscription?.cancel()
            cancelSourceProbe()
            observedMetadataStore = store
            sourceMetadataSubscription = store.libraryMetadataUpdates.sink { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.requestSourceProbe(for: pdfView, debounce: true)
                }
            }
        }

        func sourceRevisionForLoading(in pdfView: PDFView) -> ReaderDocumentSourceRevision? {
            if let preparedSource,
               preparedSource.documentID == document.id,
               preparedSource.filePath == document.filePath {
                return preparedSource.revision
            }
            if loadedFilePath == document.filePath, let loadedSourceRevision { return loadedSourceRevision }
            if requiresSynchronousSourcePreparation {
                let revision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
                AsyncPDFTileCache.shared.purgeDocument(filePath: document.filePath)
                return revision
            }
            requestSourceProbe(for: pdfView, debounce: false, checkAgainIfRunning: false)
            return nil
        }

        func invalidateForExplicitReload() {
            cancelSourceProbe()
            loadedFilePath = nil
            loadedSourceRevision = nil
            preparedSource = nil
        }

        func didLoadSourceRevision(_ revision: ReaderDocumentSourceRevision, in pdfView: PDFView) {
            loadedSourceRevision = revision
            preparedSource = nil
            // A replacement between preflight and PDFDocument(url:) must never be
            // accepted as the old handle's baseline. Verify after the actual open.
            requestSourceProbe(for: pdfView, debounce: false)
        }

        private func ownsRequestedPDFView(_ pdfView: PDFView) -> Bool {
            guard notificationsAreBound, representsRequestedDocument, let controller else { return false }
            return isPrimary ? controller.primaryPDFView === pdfView : controller.secondaryPDFView === pdfView
        }

        func requestSourceProbe(
            for pdfView: PDFView, debounce: Bool, checkAgainIfRunning: Bool = true
        ) {
            guard ownsRequestedPDFView(pdfView) else { return }
            let documentID = document.id
            let filePath = document.filePath
            if sourceProbeTask != nil,
               sourceProbeDocumentID == documentID, sourceProbeFilePath == filePath {
                if checkAgainIfRunning { sourceProbeAgain = true }
                return
            }
            cancelSourceProbe()
            sourceProbeDocumentID = documentID
            sourceProbeFilePath = filePath
            let generation = sourceProbeGeneration
            let baseline = loadedFilePath == filePath ? loadedSourceRevision : nil
            let requestedDocument = document
            let database = store.database
            sourceProbeTask = Task { @MainActor [weak self, weak pdfView] in
                if debounce {
                    do { try await Task.sleep(nanoseconds: 45_000_000) } catch { return }
                }
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .utility) {
                    var updated: MarginDocument?
                    var warning: String?
                    if requestedDocument.virtualPDF != nil {
                        do {
                            let checked = try MarginVirtualPDFService(database: database).refreshIfNeeded(requestedDocument)
                            if checked.filePath != filePath { updated = checked }
                        } catch is CancellationError {
                        } catch MarginVirtualPDFError.sourceChanged {
                            // A concurrent layout change owns the next metadata publication.
                        } catch {
                            warning = error.localizedDescription
                        }
                    }
                    let revision = ReaderDocumentSourceRevision.read(filePath: filePath)
                    if !Task.isCancelled, baseline != revision {
                        // Cached bitmap/CGPDF handles are also keyed by path.
                        // Their lane locks are kept off the interactive actor.
                        AsyncPDFTileCache.shared.purgeDocument(filePath: filePath)
                    }
                    return (revision, updated, warning)
                }
                let (revision, updated, warning) = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, let self,
                      self.sourceProbeGeneration == generation else { return }
                self.sourceProbeTask = nil
                self.sourceProbeDocumentID = nil
                self.sourceProbeFilePath = nil
                let checkAgain = self.sourceProbeAgain
                self.sourceProbeAgain = false
                guard let pdfView, self.ownsRequestedPDFView(pdfView),
                      self.document.id == documentID,
                      self.document.filePath == filePath else { return }
                if let updated, updated.filePath != filePath {
                    self.virtualSourceWarning = nil
                    self.store.reloadAll()
                    return
                }
                if warning != self.virtualSourceWarning {
                    self.virtualSourceWarning = warning
                    if let warning { self.store.showToast(warning) }
                }
                if self.loadedFilePath != filePath || self.loadedSourceRevision != revision {
                    self.preparedSource = (documentID, filePath, revision)
                    self.loadedFilePath = nil
                    self.scheduledPulseJumpID = nil
                    self.zoomPublication?.cancel()
                    self.zoomPublication = nil
                    if let staleDocument = pdfView.document {
                        SmartCropEngine.shared.cancelConfiguration(for: staleDocument)
                    }
                    if self.isPrimary, let controller = self.controller,
                       controller.primaryPDFView === pdfView {
                        controller.mountedPrimaryFilePath = nil
                        controller.clearFind()
                        controller.clearActiveSelection()
                        controller.primaryPulseOverlay?.stopPulse()
                    }
                    if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == documentID {
                        ReaderAnnotationSessionController.shared.pendingSelection = nil
                    }
                    pdfView.clearSelection()
                    // The next representable update consumes this pre-open revision
                    // and runs the existing restoration/search/theme loading path.
                    self.controller?.pdfViewReadyGeneration &+= 1
                    self.store.objectWillChange.send()
                }
                if checkAgain {
                    self.requestSourceProbe(for: pdfView, debounce: true)
                }
            }
        }

        private func cancelSourceProbe() {
            sourceProbeGeneration &+= 1
            sourceProbeTask?.cancel()
            sourceProbeTask = nil
            sourceProbeDocumentID = nil
            sourceProbeFilePath = nil
            sourceProbeAgain = false
        }

        var representsRequestedDocument: Bool {
            if isPrimary {
                return store.activeDocument?.id == document.id
                    && store.activeDocument?.filePath == document.filePath
            }
            return store.secondaryReferenceDocumentID == document.id
                && store.activeDocument?.id != document.id
        }

        func isCurrentMount(_ pdfView: PDFView) -> Bool {
            guard notificationsAreBound, representsRequestedDocument, let controller,
                  loadedFilePath == document.filePath, pdfView.document != nil else { return false }
            if isPrimary {
                return controller.primaryPDFView === pdfView
                    && controller.mountedPrimaryFilePath == document.filePath
            }
            return controller.secondaryPDFView === pdfView
        }

        /// Mount, layout and update can observe the same request in one turn.
        /// Coalesce it and verify the document again after the deferred callback.
        func schedulePendingPulseReplay(for pdfView: PDFView) {
            guard isPrimary, isCurrentMount(pdfView), let controller,
                  let mountedDocument = pdfView.document,
                  let jump = controller.pendingPulseJump ?? store.latestPulseJump,
                  jump.documentID == document.id,
                  !controller.hasConsumedPulse(jump.id),
                  abs(jump.timestamp.timeIntervalSinceNow) < 5.0,
                  scheduledPulseJumpID != jump.id else { return }
            let documentID = document.id
            let filePath = document.filePath
            scheduledPulseJumpID = jump.id
            DispatchQueue.main.async { [weak self, weak controller, weak pdfView, weak mountedDocument] in
                guard let self, self.scheduledPulseJumpID == jump.id else { return }
                defer { self.scheduledPulseJumpID = nil }
                guard let controller, let pdfView, let mountedDocument,
                      self.controller === controller,
                      self.document.id == documentID,
                      self.document.filePath == filePath,
                      self.isCurrentMount(pdfView),
                      pdfView.document === mountedDocument,
                      (controller.pendingPulseJump ?? self.store.latestPulseJump)?.id == jump.id,
                      !controller.hasConsumedPulse(jump.id),
                      abs(jump.timestamp.timeIntervalSinceNow) < 5.0 else { return }
                controller.handlePulseJump(jump, in: self.store)
            }
        }

        func schedulePageCountReconciliation(for pdfView: PDFView, loadedDocument: PDFDocument) {
            let documentID = document.id
            let filePath = document.filePath
            let count = pdfView.readerPageCount
            guard count > 0 else { return }
            DispatchQueue.main.async { [weak self, weak pdfView, weak loadedDocument] in
                guard let self, let pdfView, let loadedDocument,
                      self.document.id == documentID, self.document.filePath == filePath,
                      self.isCurrentMount(pdfView), pdfView.document === loadedDocument else { return }
                if self.store.reconcileReaderPageCount(documentID: documentID, pageCount: count, expectedFilePath: filePath) {
                    self.document.pageCount = count
                    self.document.currentPage = min(count - 1, max(0, self.document.currentPage))
                }
                self.observeViewportChanges(in: pdfView)
                if self.isPrimary { self.controller?.refreshPrimaryTOC(in: self.store) }
                (pdfView as? MarginInteractivePDFView)?.recordViewportLocation()
            }
        }

        func observeViewportChanges(in pdfView: PDFView) {
            let clip = pdfView.documentView?.enclosingScrollView?.contentView
            guard observedViewportClip !== clip else { return }
            if let viewportObserver { NotificationCenter.default.removeObserver(viewportObserver) }
            viewportObserver = nil
            observedViewportClip = clip
            guard let clip else { return }
            clip.postsBoundsChangedNotifications = true
            viewportObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let view = pdfView as? MarginInteractivePDFView else { return }
                    if let doc = view.document {
                        PDFThemeFilterPipeline.noteInteractiveScroll(for: doc)
                    }
                    view.foldEdges.overlay?.needsDisplay = true
                    view.extendedNoteOverlay?.scheduleFrameUpdate()
                    view.recordViewportLocation()
                }
            }
        }

        func bindNotifications(to pdfView: PDFView) {
            unbindNotifications()
            notificationsAreBound = true
            observeSourceUpdates(for: pdfView)
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: .readerRevealExtendedPaper, object: store, queue: .main) { [weak pdfView] message in
                MainActor.assumeIsolated {
                    guard let note = message.userInfo?["note"] as? PDFExtendedNote else { return }
                    (pdfView as? MarginInteractivePDFView)?.revealExtendedPaper(note)
                }
            })
            observers.append(nc.addObserver(forName: .marginFlushNotebookVersion, object: store, queue: .main) { [weak pdfView] message in
                MainActor.assumeIsolated {
                    guard let request = message.userInfo?["request"] as? NotebookVersionEditFlush else { return }
                    (pdfView as? MarginInteractivePDFView)?.extendedNoteOverlay?.flushVersionDraft(request)
                }
            })

            observers.append(nc.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let self, let pdfView, self.isCurrentMount(pdfView),
                          let doc = pdfView.document, let page = pdfView.currentPage else { return }
                    // Relayout may publish a transient page before its saved destination is restored.
                    // Preserve both native selection and the floating selection session during that sync.
                    guard !self.isProgrammaticPageSync,
                          pdfView.bounds.width > 10, pdfView.bounds.height > 10,
                          (pdfView as? MarginInteractivePDFView)?.pendingInitialPageIndex == nil else { return }
                    guard page.document === doc, let idx = pdfView.readerPageIndex(for: page) else { return }
                    (pdfView as? MarginInteractivePDFView)?.recordViewportLocation()
                    let session = ReaderAnnotationSessionController.shared
                    if let pending = session.pendingSelection,
                       pending.documentID == self.document.id {
                        if !pdfView.isSelectionVisibleInViewport(pageIndex: pending.pageIndex, rects: pending.pageRects) {
                            session.pendingSelection = nil
                            if !pdfView.hasVisibleCurrentSelection {
                                pdfView.clearSelection()
                            }
                        }
                    }
                    if pdfView.currentSelection != nil && !pdfView.hasVisibleCurrentSelection {
                        pdfView.clearSelection()
                    }
                    if self.isPrimary {
                        self.store.recordReaderProgress(documentID: self.document.id, pageIndex: idx)
                    } else if self.document.id != self.store.activeDocument?.id {
                        self.document.currentPage = idx
                        self.store.recordReaderProgress(documentID: self.document.id, pageIndex: idx)
                    }
                }
            })

            observers.append(nc.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let self, let pdfView, self.isCurrentMount(pdfView),
                          !self.isProgrammaticZoomSync,
                          pdfView.bounds.width > 10, pdfView.bounds.height > 10 else { return }
                    (pdfView as? MarginInteractivePDFView)?.fitsDocumentWidth = false
                    guard self.isPrimary else { return }
                    let s = Double(pdfView.scaleFactor)
                    guard s.isFinite else { return }
                    (pdfView as? MarginInteractivePDFView)?.recordViewportLocation()
                    self.zoomPublication?.cancel()
                    // Keep pinch-frame state in PDFKit. Publish/persist a settled zoom once,
                    // while lastSyncedStoreZoom continues to identify the previous store value.
                    let publication = DispatchWorkItem { [weak self, weak pdfView] in
                        guard let self, let pdfView, self.isCurrentMount(pdfView),
                              !self.isProgrammaticZoomSync,
                              abs(Double(pdfView.scaleFactor) - s) < 0.0001 else { return }
                        self.lastSyncedStoreZoom = s
                        if abs(self.store.readerZoomScale - s) > 0.01 {
                            self.store.readerZoomScale = s
                        }
                        self.zoomPublication = nil
                    }
                    self.zoomPublication = publication
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: publication)
                }
            })

            observers.append(nc.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                Task { @MainActor in
                    guard let self, let pdfView, self.isPrimary,
                          self.isCurrentMount(pdfView), let ctrl = self.controller else { return }
                    guard let selection = pdfView.currentSelection else {
                        ctrl.clearActiveSelection()
                        return
                    }
                    let pieces = ReaderPDFSelectionContent.sourceContents(of: selection, in: pdfView)
                    guard let firstPage = pieces.first?.0, let pageIdx = pdfView.readerPageIndex(for: firstPage) else {
                        ctrl.clearActiveSelection()
                        return
                    }
                    let rects = pieces.flatMap { $0.1.rects }
                    ctrl.activeSelectedText = pdfView.readerFolds == nil
                        ? (selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                        : pieces.map { $0.1.text }.joined(separator: "\n")
                    ctrl.activeSelectionPageIndex = pageIdx
                    ctrl.activeSelectionBounds = rects.reduce(CGRect.null) { $0.union($1.cgRect) }
                    ctrl.activeSelectionPDFRects = rects
                }
            })
        }

        func unbindNotifications() {
            notificationsAreBound = false
            if let viewportObserver { NotificationCenter.default.removeObserver(viewportObserver) }
            viewportObserver = nil
            observedViewportClip = nil
            cancelSourceProbe()
            foldTask?.cancel()
            foldTask = nil
            foldInput = nil
            foldResult = nil
            sourceMetadataSubscription?.cancel()
            sourceMetadataSubscription = nil
            observedMetadataStore = nil
            preparedSource = nil
            loadedSourceRevision = nil
            scheduledPulseJumpID = nil
            zoomPublication?.cancel()
            zoomPublication = nil
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()
        }
    }
}

// MARK: - Host Container NSView & Interactive Vector Overlay Subclass

/// Passive paper overlay: theme snapshots offscreen and local paper dimming when requested.
/// Dimming follows page geometry after the theme filter and never covers reader chrome.
final class OffscreenPDFThemeSnapshotNSView: NSView {
    weak var pdfView: MarginInteractivePDFView?
    private var paperBrightness: CGFloat = 1
    private weak var observedDimmingPDFView: PDFView?
    private weak var observedDimmingClipView: NSClipView?
    private var dimmingObservers: [NSObjectProtocol] = []
    private var deferredMirrorWork: DispatchWorkItem?
    private static let mirrorSettleDelayMs: Int = 140

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Debounces offscreen mirror repaints during rapid `.prohibited` scroll ticks
    /// so live scroll stays on the fast PDFKit tile path while settled `cacheDisplay`
    /// screenshots always have a fresh, faithful themed backing store.
    func scheduleDeferredMirrorDisplay(immediate: Bool = false) {
        guard NSApp?.activationPolicy() == .prohibited || paperBrightness < 0.999 else { return }
        deferredMirrorWork?.cancel()
        if immediate {
            deferredMirrorWork = nil
            needsDisplay = true
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.deferredMirrorWork = nil
                self?.needsDisplay = true
            }
        }
        deferredMirrorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.mirrorSettleDelayMs), execute: work)
    }

    func updatePaperBrightness(_ brightness: Double) {
        let next = CGFloat(brightness.isFinite ? min(1, max(0.25, brightness)) : 1)
        if paperBrightness != next {
            paperBrightness = next
            needsDisplay = true
        }
        guard next < 1, let pdfView else {
            stopObservingDimming()
            return
        }
        let clipView = pdfView.documentView?.enclosingScrollView?.contentView
        guard observedDimmingPDFView !== pdfView || observedDimmingClipView !== clipView else { return }
        stopObservingDimming()
        observedDimmingPDFView = pdfView
        observedDimmingClipView = clipView
        let center = NotificationCenter.default
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            dimmingObservers.append(center.addObserver(forName: name, object: pdfView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            })
        }
        if let clipView {
            clipView.postsBoundsChangedNotifications = true
            dimmingObservers.append(center.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            })
        }
    }

    func stopObservingDimming() {
        deferredMirrorWork?.cancel()
        deferredMirrorWork = nil
        for observer in dimmingObservers { NotificationCenter.default.removeObserver(observer) }
        dimmingObservers.removeAll()
        observedDimmingPDFView = nil
        observedDimmingClipView = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopObservingDimming() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func drawPaperDimming() {
        guard paperBrightness < 1, let pdfView, let document = pdfView.document,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let pages = pdfView.visiblePages.isEmpty
            ? (pdfView.currentPage.map { [$0] } ?? document.page(at: 0).map { [$0] } ?? [])
            : pdfView.visiblePages
        context.saveGState()
        context.clip(to: bounds)
        context.setFillColor(CGColor(gray: 0, alpha: 1 - paperBrightness))
        for page in pages {
            let pageRect = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let visiblePaper = convert(pageRect, from: pdfView).intersection(bounds)
            if !visiblePaper.isNull && !visiblePaper.isEmpty { context.fill(visiblePaper) }
        }
        context.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { drawPaperDimming() }
        // In live `.regular` user windows, `MarginThemedPDFPage.draw(with:to:)` renders directly into
        // PDFKit's Metal `PDFTileLayer` backing store. AppKit's `cacheDisplay(in:to:)` (used by
        // `.prohibited` headless `aexus-margin app screenshot`) does not composite Metal tile surfaces,
        // so mirror the themed page into the layer backing store in `.prohibited` headless mode
        // (debounced via `scheduleDeferredMirrorDisplay` so active scroll ticks never double-draw).
        guard NSApp?.activationPolicy() == .prohibited,
              let pdfView,
              let doc = pdfView.document,
              doc.pageCount > 0 else { return }

        let theme = pdfView.offscreenTheme
        let expansion = pdfView.offscreenMarginExpansion
        guard theme != .lightWhite || expansion.isActive else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: self.bounds)

        let palette = MarginTokens.palette(for: theme)
        if theme != .lightWhite {
            ctx.saveGState()
            ctx.setFillColor(palette.readerBackdrop.cgColor)
            ctx.fill(self.bounds)
            ctx.restoreGState()
        }

        let visiblePages: [PDFPage] = {
            let vp = pdfView.visiblePages
            if !vp.isEmpty { return vp }
            if let cur = pdfView.currentPage { return [cur] }
            if let p0 = doc.page(at: 0) { return [p0] }
            return []
        }()

        for page in visiblePages {
            let cropBox = page.bounds(for: pdfView.displayBox)
            guard cropBox.width > 4, cropBox.height > 4 else { continue }
            let rectInPDFView = pdfView.convert(cropBox, from: page)
            let rectInSelf = self.convert(rectInPDFView, from: pdfView)
            guard rectInSelf.intersects(self.bounds.insetBy(dx: -32, dy: -32)) else { continue }

            if theme != .lightWhite {
                ctx.saveGState()
                PDFThemeFilterPipeline.drawPaperSheetShadow(in: ctx, rect: rectInSelf, theme: theme)
                ctx.clip(to: rectInSelf)
                ctx.translateBy(x: rectInSelf.minX, y: rectInSelf.minY)
                ctx.scaleBy(x: rectInSelf.width / cropBox.width, y: rectInSelf.height / cropBox.height)
                ctx.translateBy(x: -cropBox.minX, y: -cropBox.minY)
                page.draw(with: pdfView.displayBox, to: ctx)
                ctx.restoreGState()
                PDFThemeFilterPipeline.drawPaperSheetHairline(in: ctx, rect: rectInSelf, theme: theme)
            }

            if expansion.isActive {
                ctx.saveGState()
                let rotated = abs(page.rotation % 180) == 90
                let scaleX = rectInSelf.width / max(1, rotated ? cropBox.height : cropBox.width)
                let scaleY = rectInSelf.height / max(1, rotated ? cropBox.width : cropBox.height)
                let sepCG = palette.divider.cgColor
                let zoneTintCG = palette.primaryText.withOpacity(0.02).cgColor
                ctx.setStrokeColor(sepCG)
                ctx.setLineWidth(MarginTokens.Stroke.hairline)
                ctx.setLineDash(phase: 0, lengths: [4.5, 3.2])
                let visibleMargins = PageMarginExpansion(
                    left: expansion.left * scaleX, right: expansion.right * scaleX,
                    top: expansion.top * scaleY, bottom: expansion.bottom * scaleY)
                for zone in ReaderPDFGeometry.marginZones(in: rectInSelf, margins: visibleMargins) {
                    ctx.setFillColor(zoneTintCG)
                    ctx.fill(zone.rect)
                    ctx.move(to: zone.separatorStart)
                    ctx.addLine(to: zone.separatorEnd)
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }
        }
    }
}

final class PDFPageGuideOverlayNSView: NSView {
    weak var pdfView: MarginInteractivePDFView? {
        didSet { attachObservers() }
    }
    private var observerTokens: [NSObjectProtocol] = []

    deinit {
        detachObservers()
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func detachObservers() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll(keepingCapacity: true)
    }

    private func attachObservers() {
        detachObservers()
        guard let pdfView else { return }
        let center = NotificationCenter.default
        let repaint: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.needsDisplay = true
                self?.pdfView?.extendedNoteOverlay?.scheduleFrameUpdate()
            }
        }
        observerTokens.append(center.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main, using: repaint))
        observerTokens.append(center.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main, using: repaint))
        observerTokens.append(center.addObserver(forName: .PDFViewDisplayModeChanged, object: pdfView, queue: .main, using: repaint))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView else { return }
        if let folds = pdfView.foldPresentation {
            let color = pdfView.coordinator.map { PDFThemeFilterPipeline.paperBackgroundRGBA(for: $0.store.theme).nsColor } ?? .white
            color.setFill()
            for page in pdfView.visiblePages {
                guard let slot = folds.slot(for: page), slot.marginWidth > 0, let crop = slot.crop else { continue }
                let full = convert(pdfView.convert(page.bounds(for: .cropBox), from: page), from: pdfView)
                let source = convert(pdfView.convert(crop, from: page), from: pdfView)
                CGRect(x: source.maxX, y: full.minY, width: max(0, full.maxX - source.maxX), height: full.height).fill()
            }
        }
        if let context = NSGraphicsContext.current?.cgContext { pdfView.foldEdges.draw(in: pdfView, to: context) }
        pdfView.extendTool.draw(in: self, for: pdfView)
        guard pdfView.displayMode == .twoUp || pdfView.displayMode == .twoUpContinuous else { return }
        let isDark = pdfView.coordinator.map { MarginTokens.palette(for: $0.store.theme).isDark } ?? false
        let seamColor = isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.14)
        seamColor.setFill()

        // Find adjacent side-by-side visible pages to place the 1pt spine seam exactly between them.
        let pageRects: [CGRect] = pdfView.visiblePages.map { page in
            let pageBox = page.bounds(for: pdfView.displayBox)
            let inPDF = pdfView.convert(pageBox, from: page)
            return convert(inPDF, from: pdfView)
        }.filter { !$0.isNull && !$0.isEmpty }

        var drawn = false
        if pageRects.count >= 2 {
            // Pair pages sharing a horizontal band (left page + right page).
            let sorted = pageRects.sorted { $0.minX < $1.minX }
            for i in 0..<sorted.count {
                let left = sorted[i]
                for j in (i + 1)..<sorted.count {
                    let right = sorted[j]
                    let vOverlap = min(left.maxY, right.maxY) - max(left.minY, right.minY)
                    guard vOverlap > min(left.height, right.height) * 0.45,
                          right.minX >= left.maxX - 2 else { continue }
                    let seamX = floor((left.maxX + right.minX) * 0.5)
                    let minY = max(0, min(left.minY, right.minY))
                    let maxY = min(bounds.height, max(left.maxY, right.maxY))
                    if maxY > minY {
                        CGRect(x: seamX, y: minY, width: 1.0, height: maxY - minY).fill(using: .sourceOver)
                        drawn = true
                    }
                    break
                }
            }
        }
        if !drawn && pageRects.count >= 2 {
            let seamX = floor(bounds.midX)
            CGRect(x: seamX, y: 0, width: 1.0, height: bounds.height).fill(using: .sourceOver)
        }
    }
}

final class PDFHostWrapperNSView: NSView {
    private(set) var pdfView: MarginInteractivePDFView?
    fileprivate(set) var offscreenThemeMirror: OffscreenPDFThemeSnapshotNSView?
    private(set) var pageGuides: PDFPageGuideOverlayNSView?
    private(set) var pulseOverlay: PDFPulseOverlayNSView?
    let extendedNotes = ReaderPDFExtendedNoteOverlay()
    var onMoveToWindow: ((NSWindow?) -> Void)?
    var onRefreshThemeFilters: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?(window)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onRefreshThemeFilters?()
        DispatchQueue.main.async { [weak self] in
            self?.onRefreshThemeFilters?()
        }
    }

    override func layout() {
        super.layout()
        onRefreshThemeFilters?()
        if let brightness = pdfView?.coordinator?.store.readerBrightness {
            offscreenThemeMirror?.updatePaperBrightness(brightness)
            offscreenThemeMirror?.scheduleDeferredMirrorDisplay(immediate: brightness < 0.999)
        }
        pageGuides?.needsDisplay = true
        extendedNotes.scheduleFrameUpdate()
    }

    func install(pdfView: MarginInteractivePDFView, pulseOverlay: PDFPulseOverlayNSView) {
        let mirror = OffscreenPDFThemeSnapshotNSView()
        mirror.pdfView = pdfView
        let guides = PDFPageGuideOverlayNSView()
        guides.pdfView = pdfView
        pdfView.foldEdges.overlay = guides
        self.pdfView = pdfView
        self.offscreenThemeMirror = mirror
        self.pageGuides = guides
        self.pulseOverlay = pulseOverlay
        extendedNotes.identifier = NSUserInterfaceItemIdentifier("reader.extendedNoteOverlay")
        pdfView.extendedNoteOverlay = extendedNotes

        pdfView.translatesAutoresizingMaskIntoConstraints = false
        mirror.translatesAutoresizingMaskIntoConstraints = false
        guides.translatesAutoresizingMaskIntoConstraints = false
        pulseOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pdfView)
        addSubview(mirror)
        addSubview(guides)
        addSubview(pulseOverlay)
        extendedNotes.frame = bounds
        extendedNotes.autoresizingMask = [.width, .height]
        addSubview(extendedNotes)

        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),

            mirror.leadingAnchor.constraint(equalTo: leadingAnchor),
            mirror.trailingAnchor.constraint(equalTo: trailingAnchor),
            mirror.topAnchor.constraint(equalTo: topAnchor),
            mirror.bottomAnchor.constraint(equalTo: bottomAnchor),

            guides.leadingAnchor.constraint(equalTo: leadingAnchor),
            guides.trailingAnchor.constraint(equalTo: trailingAnchor),
            guides.topAnchor.constraint(equalTo: topAnchor),
            guides.bottomAnchor.constraint(equalTo: bottomAnchor),

            pulseOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            pulseOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            pulseOverlay.topAnchor.constraint(equalTo: topAnchor),
            pulseOverlay.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}

