import Foundation

/// All selections are expressed in the original, unrotated media coordinates.
struct VirtualPDFRecordGeometry {
    let media: CGRect
    let rotation: Int
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    func normalized(_ rect: CodableRect) -> CGRect {
        if rect.isNormalized { return rect.cgRect.standardized.intersection(Self.unit) }
        guard media.width > 0, media.height > 0 else { return .null }
        return CGRect(x: (rect.x - media.minX) / media.width, y: (rect.y - media.minY) / media.height,
                      width: rect.width / media.width, height: rect.height / media.height).standardized.intersection(Self.unit)
    }

    func intersects(_ annotation: PageAnnotation, rects: [CGRect]) -> Bool {
        guard !rects.isEmpty else { return false }
        if annotation.points.isEmpty {
            let mark = normalized(annotation.rect)
            return !mark.isNull && rects.contains { $0.intersects(mark) }
        }
        func point(_ p: CodablePoint) -> CGPoint {
            annotation.rect.isNormalized ? p.cgPoint :
                CGPoint(x: (p.x - media.minX) / media.width, y: (p.y - media.minY) / media.height)
        }
        let width = max(0, annotation.lineWidth) / 2
        let expanded = rects.map { $0.insetBy(dx: -width / media.width, dy: -width / media.height) }
        var a = point(annotation.points[0])
        for p in annotation.points {
            let b = point(p)
            if expanded.contains(where: { Self.segment(a, b, intersects: $0) }) { return true }
            a = b
        }
        return false
    }

    private static func segment(_ a: CGPoint, _ b: CGPoint, intersects rect: CGRect) -> Bool {
        var first: CGFloat = 0, last: CGFloat = 1
        for (value, delta, lower, upper) in [(a.x, b.x - a.x, rect.minX, rect.maxX), (a.y, b.y - a.y, rect.minY, rect.maxY)] {
            if delta == 0 {
                if value < lower || value > upper { return false }
            } else {
                let t0 = (lower - value) / delta, t1 = (upper - value) / delta
                first = max(first, min(t0, t1))
                last = min(last, max(t0, t1))
                if first > last { return false }
            }
        }
        return true
    }

    func overlaps(_ band: PDFReadingFold.Band, rect: CGRect) -> Bool {
        let range: (CGFloat, CGFloat)
        switch (rotation % 360 + 360) % 360 {
        case 90: range = (rect.minX, rect.maxX)
        case 180: range = (rect.minY, rect.maxY)
        case 270: range = (1 - rect.maxX, 1 - rect.minX)
        default: range = (1 - rect.maxY, 1 - rect.minY)
        }
        return range.0 < band.to && range.1 > band.from
    }
}

extension MarginDatabase {
    func inheritVirtualPDFRecords(in target: MarginDocument, pages: [VirtualPDFPage], newIndices: [Int],
                                  geometry: [VirtualPDFRecordGeometry], creating: Bool, studySetID: String?,
                                  recoveryOwners: [UUID: Set<String>]? = nil) throws -> MarginDocument {
        var destination = target
        var study = studySetID.flatMap(getStudySet(id:))
        let originalStudy = study
        var copiedFolds = destination.pdfReadingFolds ?? []
        var preceding: (document: String, source: Int, target: Int, groups: [UUID: Int])?
        var sources: [String: LogicalPDFSource] = [:]

        for index in newIndices {
            let occurrence = pages[index]
            let selection = occurrence.sourceSelection ?? VirtualPDFSelection(documentID: occurrence.documentID, firstPage: occurrence.pageIndex)
            guard !creating || selection.kind == .selection else { continue }
            if sources[selection.documentID] == nil {
                guard let document = getDocument(id: selection.documentID), !document.isTrashed, document.format == .pdf else {
                    throw MarginVirtualPDFError.sourceChanged
                }
                sources[document.id] = LogicalPDFSource(document)
            }
            let logical = sources[selection.documentID]!
            let source = logical.document
            let page = try logical.index(of: occurrence, selection: selection)
            guard source.id != target.id || page != index else { throw MarginVirtualPDFError.invalidOrder }
            let scoped = selection.kind == .selection
            let wholePage = !scoped || (selection.rects.isEmpty && selection.excerptIDs.isEmpty)
            let requested = scoped ? try Self.validVirtualRects(selection.rects) : []
            let explicit = scoped ? Set(selection.excerptIDs) : []
            let eligibleOwners = [""] + (study.flatMap { $0.documentIDs.contains(source.id) ? [$0.id] : nil } ?? [])
            let owners = eligibleOwners.filter { recoveryOwners == nil || recoveryOwners?[occurrence.id]?.contains($0) == true }
            guard !owners.isEmpty else { preceding = nil; continue }
            var foldRegions: [CGRect] = []

            for owner in owners {
                let selected = explicit.compactMap(getExcerpt(id:)).filter {
                    $0.documentID == source.id && $0.pageIndex == page && $0.studySetID == owner
                }
                let regions = requested.map(\.cgRect) + selected.flatMap(\.rects).map(geometry[index].normalized).filter { !$0.isNull && !$0.isEmpty }
                // A page's folds are document-owned; either included scope may supply selection geometry.
                foldRegions.append(contentsOf: regions)
                let allNotes = scoped ? try listPDFExtendedNotes(documentID: source.id, studySetID: owner, pageIndex: page) : []
                let anchored = allNotes.filter { note in
                    wholePage || regions.contains { $0.contains(note.anchor.cgPoint) }
                }
                let ids = wholePage ? [] : explicit.union(anchored.compactMap(\.sourceExcerptID))
                let mapped = try registerVirtualExcerptPage(source: source, sourcePageIndex: page,
                                                            destination: target, destinationPageIndex: index,
                                                            occurrenceID: occurrence.id, studySetID: owner,
                                                            rects: requested, groups: ids, media: geometry[index].media)
                let attached = Set(anchored.map(\.id))
                for original in allNotes where attached.contains(original.id) || original.sourceExcerptID.flatMap({ mapped[$0] }) != nil {
                    var note = original
                    note.id = UUID().uuidString
                    note.documentID = target.id
                    note.pageIndex = index
                    note.revision = 0
                    note.sourceExcerptID = original.sourceExcerptID.flatMap { mapped[$0] }
                    for i in note.blocks.indices { note.blocks[i].id = UUID().uuidString }
                    for i in note.strokes.indices { note.strokes[i].id = UUID().uuidString }
                    _ = try savePDFExtendedNote(note)
                }

                let sourceLayers = owner.isEmpty ? source.inkLayers : study?.inkLayersByDocument?[source.id]
                var targetLayers = (owner.isEmpty ? destination.inkLayers : study?.inkLayersByDocument?[target.id]) ?? .init()
                let beforeLayers = targetLayers
                let annotations = listAnnotations(studySetID: owner, documentID: source.id, pageIndex: page)
                for var mark in annotations where wholePage || geometry[index].intersects(mark, rects: regions) {
                    mark.id = UUID().uuidString
                    mark.documentID = target.id
                    mark.pageIndex = index
                    mark.linkedNodeID = nil
                    mark.attachedNotebookAnchor = nil
                    mark.textGeometryAnchor?.sectionIndex = index
                    if source.id != target.id, let layerID = mark.inkLayerID, layerID != ReaderInkLayer.base.id {
                        if let layer = sourceLayers?.customLayers.first(where: { $0.id == layerID }) {
                            _ = try targetLayers.apply(.createOrSelect(layer.title))
                            mark.inkLayerID = targetLayers.activeID
                        } else {
                            mark.inkLayerID = nil
                        }
                    }
                    try upsertAnnotation(mark)
                }
                let layers = targetLayers.preservingDisplay(from: beforeLayers)
                if layers != beforeLayers {
                    if owner.isEmpty { destination.inkLayers = layers }
                    else {
                        var states = study?.inkLayersByDocument ?? [:]
                        states[target.id] = layers
                        study?.inkLayersByDocument = states
                    }
                }
            }
            guard scoped else { preceding = nil; continue }
            let adjacent = preceding?.document == source.id && preceding?.source == page - 1 && preceding?.target == index - 1
            let previous = adjacent ? preceding?.groups ?? [:] : [:]
            var next: [UUID: Int] = [:]
            var recoveredFolds = occurrence.recoveredFoldIDs ?? []
            for fold in source.pdfReadingFolds ?? [] {
                if recoveryOwners != nil, recoveredFolds.contains(fold.id) { continue }
                let bands = fold.bands.filter { band in
                    band.pageIndex == page && (wholePage || foldRegions.contains { geometry[index].overlaps(band, rect: $0) })
                }.map { PDFReadingFold.Band(pageIndex: index, from: $0.from, to: $0.to) }
                guard !bands.isEmpty else { continue }
                if let group = previous[fold.id] {
                    copiedFolds[group].bands.append(contentsOf: bands)
                    next[fold.id] = group
                } else {
                    next[fold.id] = copiedFolds.count
                    copiedFolds.append(.init(title: fold.title, bands: bands))
                }
                if recoveryOwners != nil { recoveredFolds.insert(fold.id) }
            }
            if recoveryOwners != nil, !recoveredFolds.isEmpty {
                destination.virtualPDF?.pages[index].recoveredFoldIDs = recoveredFolds
            }
            preceding = (source.id, page, index, next)
        }
        destination.pdfReadingFolds = copiedFolds.isEmpty ? nil : copiedFolds
        if destination != target { try upsertDocument(destination) }
        if let study, study != originalStudy { try upsertStudySet(study) }
        return destination
    }

    private struct LogicalPDFSource {
        let document: MarginDocument
        var occurrences: [UUID: Int] = [:]
        var physicalOriginals: [Int: Int] = [:]

        init(_ document: MarginDocument) {
            self.document = document
            for (i, page) in (document.virtualPDF?.pages ?? []).enumerated() {
                occurrences[page.id] = i
                if page.sourceSelection == nil, page.documentID == document.id, physicalOriginals[page.pageIndex] == nil {
                    physicalOriginals[page.pageIndex] = i
                }
            }
        }

        func index(of page: VirtualPDFPage, selection: VirtualPDFSelection) throws -> Int {
            guard selection.firstPage >= 0, selection.firstPage == selection.lastPage else { throw MarginVirtualPDFError.sourceChanged }
            if let layout = document.virtualPDF {
                // A physical source can become virtual after a selection was prepared.
                let i: Int?
                if let id = page.sourceOccurrenceID { i = occurrences[id] }
                else { i = physicalOriginals[page.pageIndex] }
                guard let i, layout.pages[i].documentID == page.documentID, layout.pages[i].pageIndex == page.pageIndex else {
                    throw MarginVirtualPDFError.sourceChanged
                }
                return i
            }
            guard page.sourceOccurrenceID == nil, document.id == page.documentID, selection.firstPage == page.pageIndex,
                  selection.firstPage < document.pageCount else { throw MarginVirtualPDFError.sourceChanged }
            return selection.firstPage
        }
    }

    static func validVirtualRects(_ rects: [CodableRect]) throws -> [CodableRect] {
        try rects.map { rect in
            guard rect.isNormalized, rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
                  rect.width > 0, rect.height > 0 else { throw MarginVirtualPDFError.invalidOrder }
            let clipped = rect.cgRect.intersection(VirtualPDFRecordGeometry.unit)
            guard !clipped.isNull, !clipped.isEmpty else { throw MarginVirtualPDFError.invalidOrder }
            return .init(clipped, isNormalized: true)
        }
    }
}
