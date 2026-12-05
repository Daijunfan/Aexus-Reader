import AppKit
import PDFKit
import MarginCore

extension Notification.Name {
    static let readerRevealExtendedPaper = Notification.Name("com.aexus.marginreader.revealExtendedPaper")
}

extension ReaderAnnotationSessionController {
    @discardableResult
    func extendAsPaper(_ selection: PendingReaderSelection, in store: MarginWorkspaceStore) throws -> PDFExtendedNote {
        let note: PDFExtendedNote
        if let id = selection.existingExcerptID {
            guard let source = store.database.getExcerpt(id: id), source.documentID == selection.documentID,
                  source.studySetID == store.readerAnnotationStudySetID else { throw PDFExtendedNoteError.unavailableOwner }
            note = try store.extendPDFExcerpt(source)
        } else {
            let payload = selection.excerptPayload
            note = try store.extendPDFSelection(documentID: selection.documentID, pageIndex: selection.pageIndex, kind: payload.kind,
                text: payload.text, ocrText: selection.ocrText, imagePath: selection.croppedImagePath, rects: selection.pageRects,
                colorIndex: store.activeColorIndex, textGeometryAnchor: selection.textGeometryAnchor).note
        }
        invalidateSelectionUIRequest()
        pendingSelection = nil
        NotificationCenter.default.post(name: .readerRevealExtendedPaper, object: store, userInfo: ["note": note])
        return note
    }
}

/// A press starting on a glyph follows PDFKit's text order. Elsewhere a
/// drag captures an image, and a click opens an independent writing area.
@MainActor
final class ReaderExtendedNoteTool {
    private struct Drag {
        let page: PDFPage
        let index: Int
        let start: CGPoint
        let viewStart: CGPoint
        let character: Int?
        let gutter: Bool
        let selectingSource: Bool
        let documentID: String
        let owner: String
    }

    private var drag: Drag?
    private var preview: [CGRect] = []
    var isTracking: Bool { drag != nil }
    var isSelectingHandSource: Bool { drag?.selectingSource == true }

    private func glyph(at point: CGPoint, on page: PDFPage) -> Int? {
        let i = page.characterIndex(at: point)
        return (0..<page.numberOfCharacters).contains(i) && page.characterBounds(at: i).insetBy(dx: -1, dy: -1).contains(point) ? i : nil
    }

    func cursor(at point: CGPoint, in view: MarginInteractivePDFView) -> NSCursor? {
        guard let hit = view.readerNoteInsertion(at: point) else { return nil }
        if hit.gutter { return .pointingHand }
        return glyph(at: hit.source, on: hit.page) == nil ? .crosshair : .iBeam
    }

    func begin(at point: CGPoint, in view: MarginInteractivePDFView, document: MarginDocument, store: MarginWorkspaceStore,
               selectingSource: Bool = false) {
        cancel(in: view)
        guard let hit = view.readerNoteInsertion(at: point), let owner = store.readerAnnotationStudySetID else { return }
        guard !selectingSource || !hit.gutter else { return }
        drag = Drag(page: hit.page, index: hit.index, start: hit.source, viewStart: point,
                    character: hit.gutter ? nil : glyph(at: hit.source, on: hit.page), gutter: hit.gutter,
                    selectingSource: selectingSource, documentID: document.id, owner: owner)
        ReaderAnnotationSessionController.shared.invalidateSelectionUIRequest()
        ReaderAnnotationSessionController.shared.pendingSelection = nil
        view.clearSelection()
    }

    private func sourceEnd(_ point: CGPoint, drag: Drag, view: MarginInteractivePDFView) -> CGPoint {
        let source = view.convert(point, to: drag.page)
        let crop = view.readerSourceCrop(for: drag.page)
        return CGPoint(x: max(crop.minX, min(crop.maxX, source.x)), y: max(crop.minY, min(crop.maxY, source.y)))
    }

    private func textSelection(_ drag: Drag, end: CGPoint, isClick: Bool) -> PDFSelection? {
        guard let first = drag.character else { return nil }
        if isClick { return drag.page.selectionForWord(at: drag.start) }
        let character = drag.page.characterIndex(at: end)
        guard (0..<drag.page.numberOfCharacters).contains(character) else {
            return drag.page.selection(for: CGRect(origin: drag.start, size: .zero).union(CGRect(origin: end, size: .zero)).insetBy(dx: -1, dy: -1))
        }
        return drag.page.selection(for: NSRange(location: min(first, character), length: abs(first - character) + 1))
    }

    func move(to point: CGPoint, in view: MarginInteractivePDFView) {
        guard let drag, !drag.gutter else { return }
        let end = sourceEnd(point, drag: drag, view: view)
        if drag.character != nil, let selected = textSelection(drag, end: end, isClick: false) {
            preview = selected.selectionsByLine().map { $0.bounds(for: drag.page).intersection(view.readerSourceCrop(for: drag.page)) }
                .filter { !$0.isNull && !$0.isEmpty }.map { view.convert($0, from: drag.page) }
        } else {
            preview = [view.convert(CGRect(origin: drag.start, size: .zero).union(CGRect(origin: end, size: .zero)), from: drag.page)]
        }
        view.foldEdges.overlay?.needsDisplay = true
    }

    func draw(in overlay: NSView, for view: MarginInteractivePDFView) {
        guard !preview.isEmpty else { return }
        for rect in preview {
            let path = NSBezierPath(rect: overlay.convert(rect, from: view))
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            path.fill()
            if drag?.character == nil {
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
    }

    func cancel(in view: MarginInteractivePDFView) {
        drag = nil
        if !preview.isEmpty { preview = []; view.foldEdges.overlay?.needsDisplay = true }
    }

    func finish(at point: CGPoint, in view: MarginInteractivePDFView, document: MarginDocument, store: MarginWorkspaceStore) {
        guard let drag else { return }
        cancel(in: view)
        guard document.id == drag.documentID, store.readerAnnotationStudySetID == drag.owner, drag.page.document === view.document else { return }
        let isClick = hypot(point.x - drag.viewStart.x, point.y - drag.viewStart.y) < 4
        let end = sourceEnd(point, drag: drag, view: view)
        if drag.gutter && !isClick { return }
        if drag.selectingSource {
            finishHandSelection(drag, end: end, isClick: isClick, view: view, store: store, document: document)
            return
        }
        if isClick, !drag.gutter, store.readerShowsAnnotations,
           let existing = view.hitTestExcerpt(at: drag.start, pageIndex: drag.index, mediaBounds: view.readerMediaBox(for: drag.page)),
           existing.studySetID == drag.owner && existing.documentID == document.id {
            do { view.revealExtendedPaper(try store.extendPDFExcerpt(existing)) }
            catch { store.showToast(error.localizedDescription) }
        } else if drag.character != nil {
            guard let selected = textSelection(drag, end: end, isClick: isClick),
                  let content = ReaderPDFSelectionContent.content(of: selected, on: drag.page,
                        clip: view.readerFolds == nil ? nil : view.readerSourceCrop(for: drag.page)) else { return }
            do {
                let saved = try store.extendPDFSelection(documentID: document.id, pageIndex: drag.index, kind: .text,
                                                         text: content.text, rects: content.rects)
                view.revealExtendedPaper(saved.note)
            } catch { store.showToast(error.localizedDescription) }
        } else if isClick {
            let media = view.readerMediaBox(for: drag.page)
            guard media.width > 0, media.height > 0 else { return }
            let anchor = CodablePoint(x: min(1, max(0, (drag.start.x - media.minX) / media.width)),
                                      y: min(1, max(0, (drag.start.y - media.minY) / media.height)))
            do {
                let note = try store.savePDFExtendedNote(.init(documentID: document.id, studySetID: drag.owner,
                    pageIndex: drag.index, anchor: anchor, mode: drag.gutter ? .margin : store.pdfExtendedDefaultMode), actionName: "插入扩展笔记")
                view.revealExtendedPaper(note)
            } catch { store.showToast(error.localizedDescription) }
        } else {
            let rect = CGRect(origin: drag.start, size: .zero).union(CGRect(origin: end, size: .zero))
            guard rect.width >= 2, rect.height >= 2 else { return }
            let crop = CodableRect(rect)
            let route = store.activeRoute
            let color = store.activeColorIndex
            let pageIndex = drag.index
            let directory = store.database.mediaDirectoryURL
            let autoOCR = store.activeStudySet?.autoOCR == true
            let text = drag.page.selection(for: rect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Task { [weak view] in
                let capture = await Task.detached(priority: .userInitiated) {
                    if autoOCR, let result = try? VisionOCREngine.recognizePage(filePath: document.filePath, pageIndex: pageIndex,
                        cropRect: crop, scale: 2, saveSnapshot: true, mediaDirectoryURL: directory), let image = result.croppedImagePath {
                        return (Optional(image), result.fullText.isEmpty ? nil : Optional(result.fullText))
                    }
                    let path = VisionOCREngine.captureHighDPICrop(filePath: document.filePath, pageIndex: pageIndex,
                                                                 cropRect: crop, scale: 2, mediaDirectoryURL: directory)
                    return (path, nil as String?)
                }.value
                guard let path = capture.0 else { store.showToast("无法生成选区截图"); return }
                guard let view, store.activeRoute == route, view.representsPaperDocument(document.id) else {
                    try? FileManager.default.removeItem(atPath: path)
                    return
                }
                do {
                    let saved = try store.extendPDFSelection(documentID: document.id, pageIndex: pageIndex, kind: .rectImage,
                        text: text.isEmpty ? (capture.1 ?? "") : text, ocrText: capture.1, imagePath: path, rects: [crop], colorIndex: color)
                    view.revealExtendedPaper(saved.note)
                } catch {
                    try? FileManager.default.removeItem(atPath: path)
                    store.showToast(error.localizedDescription)
                }
            }
        }
    }

    private func finishHandSelection(_ drag: Drag, end: CGPoint, isClick: Bool, view: MarginInteractivePDFView,
                                     store: MarginWorkspaceStore, document: MarginDocument) {
        let session = ReaderAnnotationSessionController.shared
        let request = session.beginSelectionUIRequest()
        let area = CGRect(origin: drag.start, size: .zero).union(CGRect(origin: end, size: .zero))
        func pending(_ kind: PendingReaderSelection.SourceKind, text: String, rects: [CodableRect], excerpt: Excerpt? = nil) -> PendingReaderSelection {
            let media = view.readerMediaBox(for: drag.page)
            let union = rects.compactMap { ReaderPDFGeometry.resolvedHighlight($0, mediaBounds: media) }.reduce(CGRect.null) { $0.union($1) }
            let rect = view.convert(union, from: drag.page)
            let anchor = CGRect(x: rect.minX, y: view.isFlipped ? rect.minY : view.bounds.maxY - rect.maxY,
                                width: rect.width, height: rect.height)
            return .init(sourceKind: kind, documentID: document.id, pageIndex: drag.index, selectedText: text,
                         ocrText: excerpt?.ocrText, croppedImagePath: excerpt?.imagePath, pageRects: rects,
                         overlayAnchorRect: anchor, existingExcerptID: excerpt?.id)
        }
        if isClick, let existing = view.hitTestExcerpt(at: drag.start, pageIndex: drag.index, mediaBounds: view.readerMediaBox(for: drag.page)) {
            session.pendingSelection = pending(.existingExcerpt, text: existing.text, rects: existing.rects, excerpt: existing)
        } else if drag.character != nil {
            guard let selected = textSelection(drag, end: end, isClick: isClick),
                  let text = ReaderPDFSelectionContent.content(of: selected, on: drag.page,
                      clip: view.readerFolds == nil ? nil : view.readerSourceCrop(for: drag.page)) else { return }
            session.pendingSelection = pending(.textSelection, text: text.text, rects: text.rects)
        } else {
            guard !isClick, area.width >= 2, area.height >= 2 else { return }
            let rect = CodableRect(area)
            let draft = pending(.rectSelection, text: drag.page.selection(for: area)?.string ?? "", rects: [rect])
            let directory = store.database.mediaDirectoryURL, page = drag.index
            Task { [weak view] in
                let image = await Task.detached(priority: .userInitiated) {
                    VisionOCREngine.captureHighDPICrop(filePath: document.filePath, pageIndex: page, cropRect: rect,
                                                      scale: 2, mediaDirectoryURL: directory)
                }.value
                guard let image else { return }
                guard let view, view.representsPaperDocument(document.id), store.readerAnnotationStudySetID == drag.owner,
                      session.selectionUIRequestID == request else {
                    try? FileManager.default.removeItem(atPath: image)
                    return
                }
                var selection = draft
                selection.croppedImagePath = image
                session.pendingSelection = selection
            }
        }
    }
}
