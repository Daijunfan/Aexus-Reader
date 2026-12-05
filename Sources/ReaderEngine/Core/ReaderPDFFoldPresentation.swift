import AppKit
import CoreText
import PDFKit
import MarginCore

/// PDFKit displays clipped copies of the affected pages and short markers for
/// collapsed ranges. Native page coordinates remain those of the source.
final class ReaderPDFFoldPresentation: @unchecked Sendable {
    struct Slot {
        var sourcePages: ClosedRange<Int>
        var foldIDs: Set<UUID> = []
        var crop: CGRect?
        var paperSize: CGSize?
        var marginWidth: CGFloat = 0
        var isSource: Bool { foldIDs.isEmpty && paperSize == nil }
    }

    private struct Paper {
        let id: String
        let slot: Int
        let frame: CGRect
        let pageWidth: CGFloat
    }
    struct PaperAnchor {
        let sourcePage: Int
        let noteID: String
        let offset: CGPoint
    }

    let source: PDFDocument
    let output: PDFDocument
    let slots: [Slot]
    private let displayIndexesBySource: [[Int]]
    private let layout: PDFReadingFoldLayout
    private let paperBySource: [Int: [Paper]]
    /// PDFKit keeps a copied page's media box past its source lifetime, but its
    /// content stream isn't retained by the copy.
    private let markerSources: [PDFDocument]
    let placement: PDFExtendedNotePlacement

    init?(url: URL, folds: [PDFReadingFold], notes: [PDFExtendedNote] = [], placement: PDFExtendedNotePlacement = .init()) {
        self.placement = placement
        guard let source = PDFDocument(url: url), !source.isLocked, source.pageCount > 0,
              let output = MarginThemedPDFDocument(url: url) else { return nil }
        PDFThemeFilterPipeline.installThemedPages(on: output)
        guard output.pageCount == source.pageCount else { return nil }
        let layout = PDFReadingFoldLayout(folds: folds, pageCount: source.pageCount)
        guard !layout.isEmpty || !notes.isEmpty || placement.opensMargin else { return nil }

        var slots: [Slot] = []
        let byPage = Dictionary(grouping: notes, by: \.pageIndex)
        var papers: [Int: [Paper]] = [:]
        var firstSlotBySource: [Int: Range<Int>] = [:]
        for index in 0..<source.pageCount {
            if Task.isCancelled { return nil }
            let single = index...index
            let pageNotes = byPage[index] ?? []
            guard placement.opensMargin || layout.hasFolds(at: index) || !pageNotes.isEmpty, let page = source.page(at: index) else {
                slots.append(.init(sourcePages: single))
                continue
            }
            let plan = PDFExtendedPagePlan(page: page, pageIndex: index, folds: layout, notes: pageNotes, foldMarkerHeight: 26, placement: placement)
            let start = slots.count
            var slotIndexes: [Int] = []
            for segment in plan.segments {
                switch segment.content {
                case .source(let rect):
                    slots.append(.init(sourcePages: single, crop: rect, marginWidth: plan.marginWidth))
                case .paper:
                    slots.append(.init(sourcePages: single, paperSize: segment.frame.size, marginWidth: plan.marginWidth))
                case .fold(let ids):
                    if let last = slots.last, !last.foldIDs.isDisjoint(with: ids), last.sourcePages.upperBound < index {
                        slots[slots.count - 1].sourcePages = last.sourcePages.lowerBound...index
                        slots[slots.count - 1].foldIDs.formUnion(ids)
                    } else {
                        slots.append(.init(sourcePages: single, foldIDs: ids, marginWidth: plan.marginWidth))
                    }
                }
                slotIndexes.append(slots.count - 1)
            }
            for note in plan.placements {
                guard let i = plan.segments.firstIndex(where: { note.frame.minY < $0.frame.maxY - 0.00001 }) else { continue }
                papers[index, default: []].append(Paper(id: note.noteID, slot: slotIndexes[i],
                    frame: note.frame.offsetBy(dx: 0, dy: -plan.segments[i].frame.minY), pageWidth: plan.size.width))
            }
            firstSlotBySource[index] = start..<slots.count
        }

        var markerSources: [PDFDocument] = []
        for index in firstSlotBySource.keys.sorted(by: >) {
            guard !Task.isCancelled, let original = output.page(at: index), let range = firstSlotBySource[index] else { return nil }
            let displayCrop = original.bounds(for: .cropBox)
            let width = original.rotation % 180 == 0 ? displayCrop.width : displayCrop.height
            var replacements: [PDFPage] = []
            for slot in slots[range] {
                if let crop = slot.crop {
                    guard let page = original.copy() as? PDFPage else { return nil }
                    let expanded = PDFExtendedPagePlan.extendingRight(crop, by: slot.marginWidth, rotation: page.rotation)
                    if slot.marginWidth > 0 {
                        let media = SmartCropEngine.shared.originalMediaBox(for: page)
                        page.setBounds(media.union(expanded), for: .mediaBox)
                    }
                    page.setBounds(expanded, for: .cropBox)
                    replacements.append(page)
                } else if let size = slot.paperSize {
                    let page = PDFPage()
                    page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
                    page.setBounds(CGRect(origin: .zero, size: size), for: .cropBox)
                    replacements.append(page)
                } else {
                    guard let marker = Self.marker(width: width + slot.marginWidth, pages: slot.sourcePages),
                          let page = marker.page(at: 0)?.copy() as? PDFPage else { return nil }
                    markerSources.append(marker)
                    replacements.append(page)
                }
            }
            output.removePage(at: index)
            for page in replacements.reversed() { output.insert(page, at: index) }
        }
        guard output.pageCount == slots.count else { return nil }

        var indexes = Array(repeating: [Int](), count: source.pageCount)
        for (index, slot) in slots.enumerated() {
            for sourceIndex in slot.sourcePages { indexes[sourceIndex].append(index) }
        }
        self.source = source
        self.output = output
        self.slots = slots
        self.displayIndexesBySource = indexes
        self.layout = layout
        self.paperBySource = papers
        self.markerSources = markerSources
    }

    func slot(for page: PDFPage) -> Slot? {
        let index = output.index(for: page)
        return slots.indices.contains(index) ? slots[index] : nil
    }

    func pages(at index: Int, includeMarkers: Bool) -> [PDFPage] {
        guard displayIndexesBySource.indices.contains(index) else { return [] }
        return displayIndexesBySource[index].compactMap { displayIndex in
            guard includeMarkers || slots[displayIndex].isSource else { return nil }
            return output.page(at: displayIndex)
        }
    }

    struct Gutter {
        let index: Int
        let edge: CGRect
        let width: CGFloat
        let scale: CGFloat
    }

    @MainActor func visibleGutters(in view: PDFView) -> [Gutter] {
        view.visiblePages.compactMap { page in
            guard let slot = slot(for: page), slot.marginWidth > 0 else { return nil }
            let box = page.bounds(for: .cropBox)
            let viewRect = view.convert(box, from: page)
            let uprightWidth = abs(page.rotation) % 180 == 90 ? box.height : box.width
            guard uprightWidth > 0, viewRect.width > 0, viewRect.intersects(view.bounds) else { return nil }
            let scale = viewRect.width / uprightWidth
            let x = viewRect.maxX - slot.marginWidth * scale
            let edge = CGRect(x: x - 4, y: viewRect.minY, width: 8, height: viewRect.height)
            return Gutter(index: output.index(for: page), edge: edge, width: slot.marginWidth, scale: scale)
        }
    }

    @MainActor func paperFrames(in view: PDFView) -> [String: CGRect] {
        guard !paperBySource.isEmpty else { return [:] }
        var visibleIndexes = Set(view.visiblePages.compactMap { slot(for: $0)?.sourcePages.lowerBound })
        if let current = view.currentPage.flatMap(slot(for:)) { visibleIndexes.insert(current.sourcePages.lowerBound) }
        var result: [String: CGRect] = [:]
        for i in visibleIndexes {
            for paper in paperBySource[i] ?? [] {
                result[paper.id] = frame(for: paper, in: view)
            }
        }
        return result
    }

    @MainActor private func frame(for paper: Paper, in view: PDFView) -> CGRect? {
        guard let page = output.page(at: paper.slot) else { return nil }
        let pageRect = view.convert(page.bounds(for: .cropBox), from: page)
        let scale = pageRect.width / paper.pageWidth
        guard scale > 0 else { return nil }
        let local = paper.frame
        let y = view.isFlipped ? pageRect.minY + local.minY * scale : pageRect.maxY - local.maxY * scale
        return CGRect(x: pageRect.minX + local.minX * scale, y: y, width: local.width * scale, height: local.height * scale)
    }

    @MainActor func paperPosition(_ note: PDFExtendedNote, in view: PDFView) -> (page: PDFPage, frame: CGRect)? {
        guard let paper = paperBySource[note.pageIndex]?.first(where: { $0.id == note.id }),
              let page = output.page(at: paper.slot), let rect = frame(for: paper, in: view) else { return nil }
        return (page, rect)
    }

    func foldsHiding(pageIndex: Int, sourceRect: CGRect?) -> Set<UUID> {
        guard let page = source.page(at: pageIndex), layout.hasFolds(at: pageIndex) else { return [] }
        if sourceRect == nil && !pages(at: pageIndex, includeMarkers: false).isEmpty { return [] }
        return layout.hidingIDs(at: pageIndex, on: page, intersecting: sourceRect)
    }

    func fitsContentChanges(from previous: [PDFExtendedNote], to notes: [PDFExtendedNote]) -> Bool {
        guard previous.count == notes.count else { return false }
        for (old, new) in zip(previous, notes) where old != new {
            guard old.id == new.id, old.pageIndex == new.pageIndex, old.anchor == new.anchor, old.mode == new.mode else { return false }
            var displayed = new
            displayed.mode = placement.displayMode(for: new.mode)
            if displayed.mode != .collapsed, let paper = paperBySource[new.pageIndex]?.first(where: { $0.id == new.id }),
               abs(PDFExtendedNoteRenderer.height(of: displayed, width: paper.frame.width) - paper.frame.height) > 0.001 { return false }
        }
        return true
    }

    func paperAnchor(at destination: PDFDestination) -> PaperAnchor? {
        guard let page = destination.page, let slot = slot(for: page), slot.paperSize != nil,
              let paper = paperBySource[slot.sourcePages.lowerBound]?.first(where: {
                  $0.slot == output.index(for: page) && $0.frame.minX == 0
              }) else { return nil }
        let box = page.bounds(for: .cropBox)
        return PaperAnchor(sourcePage: slot.sourcePages.lowerBound, noteID: paper.id,
                           offset: CGPoint(x: destination.point.x - box.minX - paper.frame.minX,
                                           y: box.maxY - destination.point.y - paper.frame.minY))
    }

    func destination(for anchor: PaperAnchor) -> PDFDestination? {
        guard let paper = paperBySource[anchor.sourcePage]?.first(where: { $0.id == anchor.noteID }),
              let page = output.page(at: paper.slot) else { return nil }
        let x = paper.frame.minX + min(paper.frame.width, max(0, anchor.offset.x))
        let y = paper.frame.minY + min(paper.frame.height, max(0, anchor.offset.y))
        let crop = page.bounds(for: .cropBox)
        let point: CGPoint
        switch (page.rotation % 360 + 360) % 360 {
        case 90: point = CGPoint(x: crop.minX + y, y: crop.minY + x)
        case 180: point = CGPoint(x: crop.maxX - x, y: crop.minY + y)
        case 270: point = CGPoint(x: crop.maxX - y, y: crop.maxY - x)
        default: point = CGPoint(x: crop.minX + x, y: crop.maxY - y)
        }
        return PDFDestination(page: page, at: point)
    }

    private static func marker(width: CGFloat, pages: ClosedRange<Int>) -> PDFDocument? {
        var box = CGRect(x: 0, y: 0, width: max(1, width), height: 26)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        let neutral = CGColor(gray: 0.46, alpha: 1)
        let labelStart = max(12, box.maxX - 124)
        context.setStrokeColor(neutral)
        context.setLineWidth(0.8)
        context.setLineDash(phase: 0, lengths: [4, 4])
        context.move(to: CGPoint(x: 12, y: box.midY))
        context.addLine(to: CGPoint(x: max(12, labelStart - 10), y: box.midY))
        context.strokePath()
        let span = pages.count == 1 ? "第 \(pages.lowerBound + 1) 页" : "\(pages.lowerBound + 1)–\(pages.upperBound + 1) 页"
        let label = NSAttributedString(string: "\(span) · 展开折叠", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 11, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): neutral
        ])
        context.textPosition = CGPoint(x: labelStart, y: box.midY - 4)
        CTLineDraw(CTLineCreateWithAttributedString(label), context)
        context.endPDFPage()
        context.closePDF()
        guard let markerDoc = MarginThemedPDFDocument(data: data as Data) else { return nil }
        PDFThemeFilterPipeline.installThemedPages(on: markerDoc)
        return markerDoc
    }
}

extension PDFView {
    var readerFolds: ReaderPDFFoldPresentation? { (self as? MarginInteractivePDFView)?.foldPresentation }
    var readerSourceDocument: PDFDocument? { readerFolds?.source ?? document }
    var readerPageCount: Int { readerSourceDocument?.pageCount ?? 0 }

    func readerExtendedNoteFrames() -> [String: CGRect] { readerFolds?.paperFrames(in: self) ?? [:] }

    func readerSourceCrop(for page: PDFPage) -> CGRect {
        readerFolds?.slot(for: page)?.crop ?? page.bounds(for: displayBox)
    }

    func readerMediaBox(for page: PDFPage) -> CGRect {
        if let folds = readerFolds, let index = folds.slot(for: page)?.sourcePages.lowerBound,
           let original = folds.source.page(at: index) { return original.bounds(for: .mediaBox) }
        return SmartCropEngine.shared.originalMediaBox(for: page)
    }

    func readerIsNotePaper(at point: CGPoint) -> Bool {
        guard let folds = readerFolds, let page = page(for: point, nearest: false), let slot = folds.slot(for: page) else { return false }
        if slot.paperSize != nil { return true }
        return slot.marginWidth > 0 && slot.isSource && !readerSourceCrop(for: page).contains(convert(point, to: page))
    }

    /// Writing in the empty right margin uses the adjacent location on the
    /// original paper. Selection and document ink continue to use source hits only.
    func readerNoteInsertion(at point: CGPoint) -> (page: PDFPage, index: Int, source: CGPoint, gutter: Bool)? {
        guard let page = page(for: point, nearest: false), let index = readerPageIndex(for: page),
              readerFolds?.slot(for: page)?.isSource != false else { return nil }
        let source = convert(point, to: page)
        let crop = readerSourceCrop(for: page)
        if crop.contains(source) { return (page, index, source, false) }
        guard let presentation = readerFolds, presentation.placement.opensMargin,
              (presentation.slot(for: page)?.marginWidth ?? 0) > 0,
              !readerExtendedNoteFrames().values.contains(where: { $0.contains(point) }) else { return nil }
        let paper = convert(crop, from: page)
        let full = convert(page.bounds(for: displayBox), from: page)
        guard full.contains(point), point.x >= paper.maxX, point.y >= paper.minY, point.y <= paper.maxY else { return nil }
        let edge = convert(CGPoint(x: paper.maxX, y: point.y), to: page)
        return (page, index, CGPoint(x: min(crop.maxX, max(crop.minX, edge.x)), y: min(crop.maxY, max(crop.minY, edge.y))), true)
    }

    func readerPageIndex(for page: PDFPage) -> Int? {
        if let slot = readerFolds?.slot(for: page) { return slot.sourcePages.lowerBound }
        let index = document?.index(for: page) ?? NSNotFound
        return index == NSNotFound ? nil : index
    }

    func readerPages(at index: Int, includeMarkers: Bool = false) -> [PDFPage] {
        if let readerFolds { return readerFolds.pages(at: index, includeMarkers: includeMarkers) }
        return document?.page(at: index).map { [$0] } ?? []
    }

    func readerPage(at index: Int, containing rect: CGRect? = nil) -> PDFPage? {
        let pages = readerPages(at: index)
        if let rect, readerFolds != nil {
            return pages.first { readerSourceCrop(for: $0).intersects(rect) }
        }
        return pages.first ?? readerPages(at: index, includeMarkers: true).first
    }

    func readerPage(_ page: PDFPage, represents index: Int) -> Bool {
        if let slot = readerFolds?.slot(for: page) { return slot.sourcePages.contains(index) }
        return readerPageIndex(for: page) == index
    }

    func readerContentPage(at index: Int, near viewPoint: CGPoint) -> PDFPage? {
        if readerIsNotePaper(at: viewPoint) { return nil }
        if readerFolds != nil, let hit = page(for: viewPoint, nearest: true),
           readerPageIndex(for: hit) == index, readerFolds?.slot(for: hit)?.isSource == true,
           !readerIsNotePaper(at: viewPoint) { return hit }
        return readerPages(at: index).first
    }
}
