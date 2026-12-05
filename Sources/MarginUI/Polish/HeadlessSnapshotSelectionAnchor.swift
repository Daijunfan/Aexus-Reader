import AppKit
import PDFKit
import MarginCore
import ReaderEngine

/// Snapshot fixture selection uses the same persisted excerpt and PDFKit transforms
/// as the live reader. It never substitutes a fixed root position or sample text.
@MainActor
enum HeadlessSnapshotSelectionAnchor {
    static func resolve(in rootView: NSView, store: MarginWorkspaceStore) throws
        -> (selection: PendingReaderSelection, anchor: CGRect) {
        var pdfViews: [PDFView] = []
        func collect(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            if let pdf = view as? PDFView { pdfViews.append(pdf); return }
            for child in view.subviews { collect(child) }
        }
        collect(rootView)
        guard let activeDocument = store.activeDocument else { throw missingAnchor() }
        let activeURL = URL(fileURLWithPath: activeDocument.filePath)
            .standardizedFileURL.resolvingSymlinksInPath()
        for pdf in pdfViews {
            guard let document = pdf.document else { continue }
            if let actualURL = document.documentURL {
                guard actualURL.standardizedFileURL.resolvingSymlinksInPath() == activeURL else { continue }
            } else if pdfViews.count != 1 {
                continue
            }
            let viewport = pdf.convert(pdf.bounds, to: rootView).intersection(rootView.bounds)
            let visiblePages = pdf.visiblePages.isEmpty
                ? [pdf.currentPage].compactMap { $0 } : pdf.visiblePages
            for excerpt in store.excerpts where excerpt.documentID == activeDocument.id {
                if store.isDocumentReaderVisible && !excerpt.studySetID.isEmpty { continue }
                guard excerpt.pageIndex >= 0, excerpt.pageIndex < document.pageCount,
                      let page = document.page(at: excerpt.pageIndex),
                      visiblePages.contains(where: { $0 === page }) else { continue }
                let pageBounds = page.bounds(for: pdf.displayBox)
                var pageRect = CGRect.null
                for rect in excerpt.rects {
                    let actual = rect.isNormalized
                        ? CGRect(x: pageBounds.minX + rect.x * pageBounds.width,
                                 y: pageBounds.minY + rect.y * pageBounds.height,
                                 width: rect.width * pageBounds.width,
                                 height: rect.height * pageBounds.height)
                        : rect.cgRect
                    guard actual.width > 0, actual.height > 0 else { continue }
                    pageRect = pageRect.union(actual)
                }
                guard !pageRect.isNull else { continue }
                let rootRect = pdf.convert(pdf.convert(pageRect, from: page), to: rootView)
                guard rootRect.intersects(viewport), rootRect.width > 0, rootRect.height > 0 else { continue }
                let anchor = CGRect(
                    x: rootRect.minX,
                    y: rootView.isFlipped ? rootRect.minY : rootView.bounds.height - rootRect.maxY,
                    width: rootRect.width, height: rootRect.height)
                let selection = PendingReaderSelection(
                    sourceKind: .existingExcerpt,
                    documentID: excerpt.documentID,
                    pageIndex: excerpt.pageIndex,
                    selectedText: excerpt.text,
                    ocrText: excerpt.ocrText,
                    croppedImagePath: excerpt.imagePath,
                    pageRects: excerpt.rects,
                    overlayAnchorRect: anchor,
                    existingExcerptID: excerpt.id)
                return (selection, anchor)
            }
        }
        throw missingAnchor()
    }

    private static func missingAnchor() -> NSError {
        NSError(domain: "HeadlessUISnapshotEngine", code: 9, userInfo: [
            NSLocalizedDescriptionKey:
                "The excerpt overlay requires an actual visible excerpt in the active PDF. Supply a populated database or --demo."
        ])
    }
}
