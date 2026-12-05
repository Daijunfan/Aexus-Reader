import Foundation
import PDFKit
import CryptoKit
import UniformTypeIdentifiers

/// A page occurrence owns its position and annotations in a virtual document.
/// Two occurrences of the same source page can be reordered independently.
public struct VirtualPDFPage: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    /// Physical page used for PDF contents even when the logical source is virtual.
    public let documentID: String
    public let pageIndex: Int
    /// The immediate source owns the annotations seen by the user at insertion.
    public let sourceSelection: VirtualPDFSelection?
    public let sourceOccurrenceID: UUID?
    /// Set only by explicit recovery of an older, provenance-free occurrence.
    public internal(set) var recoveredSourceNotes: Bool?
    /// Preserve document-owned fold snapshots even if the user later edits or deletes them.
    var recoveredFoldIDs: Set<UUID>?

    public init(id: UUID = UUID(), documentID: String, pageIndex: Int,
                sourceSelection: VirtualPDFSelection? = nil, sourceOccurrenceID: UUID? = nil) {
        self.id = id
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.sourceSelection = sourceSelection
        self.sourceOccurrenceID = sourceOccurrenceID
    }

    func recording(_ source: VirtualPDFSelection, recovered: Bool = false) -> Self {
        var result = Self(id: id, documentID: documentID, pageIndex: pageIndex,
                          sourceSelection: source, sourceOccurrenceID: sourceOccurrenceID)
        result.recoveredSourceNotes = recovered ? true : nil
        result.recoveredFoldIDs = recoveredFoldIDs
        return result
    }
}

public struct VirtualPDFLayout: Codable, Hashable, Sendable {
    public var pages: [VirtualPDFPage]
    /// Populated when the destination was originally a physical PDF.
    public var basePDFPath: String?
    var sourceVersions: [String: String]?

    public init(pages: [VirtualPDFPage], basePDFPath: String? = nil) {
        self.pages = pages
        self.basePDFPath = basePDFPath
    }
}

public struct VirtualPDFSelection: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case pages, contents, selection }
    public let documentID: String
    /// Zero-based inclusive positions in the source's current reading order.
    public let firstPage: Int
    public let lastPage: Int
    public let kind: Kind
    /// Bottom-left fractions of the unrotated source media box. They scope note data, not the PDF page crop.
    public let rects: [CodableRect]
    public let excerptIDs: [String]

    public init(documentID: String, firstPage: Int, lastPage: Int? = nil, kind: Kind = .pages,
                rects: [CodableRect] = [], excerptIDs: [String] = []) {
        self.documentID = documentID
        self.firstPage = firstPage
        self.lastPage = lastPage ?? firstPage
        self.kind = kind
        self.rects = rects
        self.excerptIDs = excerptIDs
    }

    private enum CodingKeys: String, CodingKey { case documentID, firstPage, lastPage, kind, rects, excerptIDs }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(documentID: try values.decode(String.self, forKey: .documentID),
                  firstPage: try values.decode(Int.self, forKey: .firstPage),
                  lastPage: try values.decodeIfPresent(Int.self, forKey: .lastPage),
                  kind: try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .pages,
                  rects: try values.decodeIfPresent([CodableRect].self, forKey: .rects) ?? [],
                  excerptIDs: try values.decodeIfPresent([String].self, forKey: .excerptIDs) ?? [])
    }

    public static let dragType = UTType(exportedAs: "com.aexus.marginreader.pdf-pages", conformingTo: .data)

    public func dragProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.dragType.identifier, visibility: .ownProcess) { completion in
            do { completion(try JSONEncoder().encode(self), nil) }
            catch { completion(nil, error) }
            return nil
        }
        return provider
    }

    @discardableResult
    public static func acceptDrop(
        _ providers: [NSItemProvider], perform: @escaping @MainActor (VirtualPDFSelection) -> Void
    ) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(dragType.identifier) }) else {
            return false
        }
        return acceptOrderedDrop([provider]) { if let first = $0.first { perform(first) } }
    }
}

public struct VirtualPDFEditorRequest: Identifiable, Sendable {
    public enum Mode: Sendable {
        case create
        case append(String)
        case edit(String)
    }

    public let id = UUID()
    public let mode: Mode
    public let selections: [VirtualPDFSelection]
    public var selection: VirtualPDFSelection? { selections.first }

    public init(mode: Mode, selection: VirtualPDFSelection? = nil) {
        self.mode = mode
        self.selections = selection.map { [$0] } ?? []
    }

    public init(mode: Mode, selections: [VirtualPDFSelection]) {
        self.mode = mode
        self.selections = selections
    }
}

public enum MarginVirtualPDFError: LocalizedError {
    case empty
    case unavailableSource(String)
    case invalidPage(String, Int)
    case invalidOrder
    case sourceChanged
    case outputFailed
    case pageHasNotes(Int)
    case notLegacyOccurrence
    case recoveryPolicyChanged

    public var errorDescription: String? {
        switch self {
        case .empty: return "请至少保留一页"
        case .unavailableSource(let title): return "无法读取 PDF 来源「\(title)」"
        case .invalidPage(let title, let page): return "「\(title)」没有第 \(page == Int.max ? page : page + 1) 页"
        case .invalidOrder: return "书页清单已变化，请重新打开重组面板"
        case .sourceChanged: return "原文或书页清单有更新，请重试"
        case .outputFailed: return "虚拟 PDF 生成失败"
        case .pageHasNotes(let page): return "第 \(page + 1) 页仍有笔记或书签，可在新文档中重组其他页"
        case .notLegacyOccurrence: return "请选择旧虚拟文档中来自其他 PDF 的页"
        case .recoveryPolicyChanged: return "这次选择与该旧页已补入的范围不同，请保留原策略"
        }
    }
}

/// The layout is authoritative. A versioned managed PDF is a rebuildable
/// representation shared by the existing PDFKit reader, OCR and exporters.
public struct MarginVirtualPDFService: Sendable {
    public let database: MarginDatabase

    public init(database: MarginDatabase) { self.database = database }

    public func pages(from selection: VirtualPDFSelection) throws -> [VirtualPDFPage] {
        guard let document = database.getDocument(id: selection.documentID), !document.isTrashed,
              document.format == .pdf else { throw MarginVirtualPDFError.unavailableSource(selection.documentID) }
        guard selection.firstPage >= 0, selection.lastPage >= selection.firstPage,
              selection.lastPage < document.pageCount else {
            throw MarginVirtualPDFError.invalidPage(document.title, max(0, selection.lastPage))
        }
        let sourcePages = document.virtualPDF?.pages
        if let sourcePages, selection.lastPage >= sourcePages.count { throw MarginVirtualPDFError.invalidOrder }
        return (selection.firstPage...selection.lastPage).map { index in
            let upstream = sourcePages?[index]
            let logical = VirtualPDFSelection(documentID: document.id, firstPage: index, kind: selection.kind,
                                              rects: selection.rects, excerptIDs: selection.excerptIDs)
            return VirtualPDFPage(documentID: upstream?.documentID ?? document.id, pageIndex: upstream?.pageIndex ?? index,
                                  sourceSelection: logical, sourceOccurrenceID: upstream?.id)
        }
    }

    public func create(
        title: String, pages: [VirtualPDFPage], folderID: String? = nil, studySetID: String? = nil
    ) throws -> MarginDocument {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let document = MarginDocument(title: title.isEmpty ? "重组文档" : title, filePath: "", folderID: folderID)
        return try publish(VirtualPDFLayout(pages: pages), document: document, creating: true, studySetID: studySetID)
    }

    public func append(_ pages: [VirtualPDFPage], to document: MarginDocument, studySetID: String? = nil) throws -> MarginDocument {
        guard !pages.isEmpty else { throw MarginVirtualPDFError.empty }
        guard document.format == .pdf else { throw MarginVirtualPDFError.unavailableSource(document.title) }
        var layout = document.virtualPDF ?? VirtualPDFLayout(
            pages: (0..<document.pageCount).map { VirtualPDFPage(documentID: document.id, pageIndex: $0) },
            basePDFPath: document.filePath
        )
        layout.pages.append(contentsOf: pages)
        return try publish(layout, document: document, studySetID: studySetID)
    }

    /// Reorder retained occurrences or remove unannotated occurrences.
    /// The caller can include newly selected occurrences in the same edit.
    public func replacePages(_ pages: [VirtualPDFPage], in document: MarginDocument, studySetID: String? = nil) throws -> MarginDocument {
        guard var layout = document.virtualPDF else { throw MarginVirtualPDFError.invalidOrder }
        if layout.pages == pages { return document }
        let oldEntries = Dictionary(layout.pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard oldEntries.count == layout.pages.count else { throw MarginVirtualPDFError.invalidOrder }
        layout.pages = try pages.map { incoming in
            guard let existing = oldEntries[incoming.id] else { return incoming }
            // Older clients may only hold an occurrence ID and physical page.
            // Reordering that occurrence must retain its authoritative provenance.
            if incoming == existing || (incoming.sourceSelection == nil && incoming.sourceOccurrenceID == nil
                && incoming.recoveredSourceNotes == nil && incoming.documentID == existing.documentID
                && incoming.pageIndex == existing.pageIndex) { return existing }
            throw MarginVirtualPDFError.invalidOrder
        }
        if layout.pages == document.virtualPDF?.pages { return document }
        return try publish(layout, document: document, studySetID: studySetID)
    }

    public func refreshIfNeeded(_ document: MarginDocument) throws -> MarginDocument {
        guard let layout = document.virtualPDF else { return document }
        let sources = try resolve(layout, destinationID: document.id)
        if FileManager.default.fileExists(atPath: document.filePath),
           layout.sourceVersions == sources.mapValues(\.revision) {
            return document
        }
        return try publish(layout, document: document, sources: sources)
    }

    public func source(of document: MarginDocument, pageIndex: Int) -> (document: MarginDocument, pageIndex: Int)? {
        guard let pages = document.virtualPDF?.pages, pages.indices.contains(pageIndex),
              let original = database.getDocument(id: pages[pageIndex].documentID), !original.isTrashed else { return nil }
        let physicalPage = pages[pageIndex].pageIndex
        guard physicalPage >= 0 else { return nil }
        if let layout = original.virtualPDF {
            guard let displayIndex = layout.pages.firstIndex(where: {
                $0.documentID == original.id && $0.pageIndex == physicalPage
            }) else { return nil }
            return (original, displayIndex)
        }
        return original.pageCount > physicalPage ? (original, physicalPage) : nil
    }

    private struct Source: Equatable {
        let path: String
        let title: String
        let revision: String
    }

    private func resolve(_ layout: VirtualPDFLayout, destinationID: String) throws -> [String: Source] {
        var result: [String: Source] = [:]
        for id in Set(layout.pages.map(\.documentID)) {
            guard let source = database.getDocument(id: id), source.format == .pdf else {
                throw MarginVirtualPDFError.unavailableSource(id)
            }
            let path = id == destinationID ? layout.basePDFPath
                : (source.virtualPDF == nil ? source.filePath : source.virtualPDF?.basePDFPath)
            guard let path, !path.isEmpty,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let bytes = attributes[.size] as? NSNumber,
                  let time = attributes[.modificationDate] as? Date else {
                throw MarginVirtualPDFError.unavailableSource(source.title)
            }
            let fileNumber = attributes[.systemFileNumber] as? NSNumber
            let volume = attributes[.systemNumber] as? NSNumber
            let revision = "\(path)|\(volume?.stringValue ?? "")|\(fileNumber?.stringValue ?? "")|\(bytes)|\(time.timeIntervalSinceReferenceDate)"
            result[id] = Source(path: path, title: source.title, revision: revision)
        }
        return result
    }

    private func publish(
        _ requestedLayout: VirtualPDFLayout, document: MarginDocument, creating: Bool = false,
        studySetID: String? = nil, sources checkedSources: [String: Source]? = nil
    ) throws -> MarginDocument {
        guard !requestedLayout.pages.isEmpty else { throw MarginVirtualPDFError.empty }
        guard Set(requestedLayout.pages.map(\.id)).count == requestedLayout.pages.count else {
            throw MarginVirtualPDFError.invalidOrder
        }
        let sources = try checkedSources ?? resolve(requestedLayout, destinationID: document.id)
        var layout = requestedLayout
        // Programmatic callers may supply bare physical references. Record the origin
        // of new entries without silently migrating pre-existing legacy occurrences.
        let retainedIDs = Set((document.virtualPDF?.pages ?? (creating ? [] : Array(layout.pages.prefix(document.pageCount)))).map(\.id))
        for i in layout.pages.indices where layout.pages[i].sourceSelection == nil && !retainedIDs.contains(layout.pages[i].id) {
            let page = layout.pages[i]
            layout.pages[i] = page.recording(.init(documentID: page.documentID, firstPage: page.pageIndex))
        }
        layout.sourceVersions = sources.mapValues(\.revision)
        let directory = cacheDirectory(for: document.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(UUID().uuidString).pdf")
        var committed = false
        defer {
            if !committed { try? FileManager.default.removeItem(at: destination) }
        }

        var opened: [String: PDFDocument] = [:]
        let pdf = PDFDocument()
        let outline = PDFOutline()
        var previousSource: (id: String, page: Int)?
        var resolvedPages: [(pageIndex: Int, rawText: String, ocrText: String)] = []
        var geometry: [VirtualPDFRecordGeometry] = []
        for (index, reference) in layout.pages.enumerated() {
            try Task.checkCancellation()
            guard let source = sources[reference.documentID] else { throw MarginVirtualPDFError.invalidOrder }
            if opened[reference.documentID] == nil {
                guard let original = PDFDocument(url: URL(fileURLWithPath: source.path)), !original.isLocked else {
                    throw MarginVirtualPDFError.unavailableSource(source.title)
                }
                opened[reference.documentID] = original
            }
            guard let original = opened[reference.documentID], reference.pageIndex >= 0,
                  reference.pageIndex < original.pageCount,
                  let page = original.page(at: reference.pageIndex)?.copy() as? PDFPage else {
                throw MarginVirtualPDFError.invalidPage(source.title, max(0, reference.pageIndex))
            }
            pdf.insert(page, at: index)
            geometry.append(.init(media: page.bounds(for: .mediaBox), rotation: page.rotation))
            if previousSource?.id != reference.documentID || previousSource?.page != reference.pageIndex - 1 {
                let entry = PDFOutline()
                entry.label = "\(source.title) · \(reference.pageIndex + 1)"
                entry.destination = PDFDestination(page: page, at: .zero)
                outline.insertChild(entry, at: outline.numberOfChildren)
            }
            previousSource = (reference.documentID, reference.pageIndex)
            let raw = page.string ?? ""
            if !raw.isEmpty { resolvedPages.append((index, raw, "")) }
        }
        pdf.outlineRoot = outline
        guard pdf.write(to: destination),
              let bytes = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              bytes > 0 else { throw MarginVirtualPDFError.outputFailed }
        try Task.checkCancellation()

        let result = try database.inTransaction {
            guard try resolve(layout, destinationID: document.id) == sources else {
                throw MarginVirtualPDFError.sourceChanged
            }
            let current = database.getDocument(id: document.id)
            guard creating ? current == nil
                    : current?.isTrashed == false && current?.filePath == document.filePath
                        && current?.virtualPDF?.pages == document.virtualPDF?.pages
                        && current?.pageCount == document.pageCount else {
                throw MarginVirtualPDFError.sourceChanged
            }
            var updated = current ?? document
            let newPositions = Dictionary(uniqueKeysWithValues: layout.pages.enumerated().map { ($0.element.id, $0.offset) })
            let positions: [Int: Int]
            if let oldLayout = document.virtualPDF {
                positions = Dictionary(uniqueKeysWithValues: oldLayout.pages.enumerated().compactMap { index, page in
                    newPositions[page.id].map { (index, $0) }
                })
            } else if creating {
                positions = [:]
            } else {
                // First append leaves all original physical pages at their old indexes.
                positions = Dictionary(uniqueKeysWithValues: (0..<document.pageCount).map { ($0, $0) })
            }
            let remapped = !creating && (positions.count != document.pageCount || positions.contains { $0.key != $0.value })
            if remapped {
                try database.remapVirtualPDFAnchors(documentID: document.id, positions: positions)
                let folds = updated.pdfReadingFolds?.compactMap { fold -> PDFReadingFold? in
                    var moved = fold
                    moved.bands = fold.bands.compactMap { band in
                        positions[band.pageIndex].map { .init(pageIndex: $0, from: band.from, to: band.to) }
                    }
                    return moved.bands.isEmpty ? nil : moved
                } ?? []
                updated.pdfReadingFolds = folds.isEmpty ? nil : folds
                try MarginDocumentTOCResolver.remapBookmarkNotes(for: updated, positions: positions, database: database)
                updated.bookmarks = try updated.bookmarks.map {
                    guard let page = positions[$0] else { throw MarginVirtualPDFError.pageHasNotes($0) }
                    return page
                }.sorted()
                updated.currentPage = positions[updated.currentPage] ?? min(updated.currentPage, layout.pages.count - 1)
            }
            let oldOCR = Dictionary<Int, String>(uniqueKeysWithValues: positions.compactMap { previous, current -> (Int, String)? in
                if let oldLayout = document.virtualPDF {
                    let source = layout.pages[current].documentID
                    guard oldLayout.sourceVersions?[source] == layout.sourceVersions?[source] else { return nil }
                }
                return database.getDocumentPageText(documentID: document.id, pageIndex: previous).flatMap {
                    $0.ocrText.isEmpty ? nil : (current, $0.ocrText)
                }
            })
            var indexedText = Dictionary(uniqueKeysWithValues: resolvedPages.map { ($0.pageIndex, $0.rawText) })
            for index in oldOCR.keys where indexedText[index] == nil { indexedText[index] = "" }
            updated.filePath = destination.path
            updated.fileSize = Int64(bytes)
            updated.coverImagePath = nil
            updated.virtualPDF = layout
            updated.pageCount = layout.pages.count
            updated.readingProgress = Double(updated.currentPage + 1) / Double(updated.pageCount)
            try database.upsertDocument(updated)
            try database.replaceDocumentPageTexts(documentID: updated.id, pageTexts: indexedText.map {
                ($0.key, $0.value, oldOCR[$0.key] ?? "")
            })
            if let studySetID {
                guard var study = database.getStudySet(id: studySetID), !study.isTrashed else {
                    throw MarginVirtualPDFError.sourceChanged
                }
                if !study.documentIDs.contains(updated.id) {
                    study.documentIDs.append(updated.id)
                    try database.upsertStudySet(study)
                }
            }
            // Retained occurrence IDs already own their snapshots and subscriptions.
            // The initial physical pages of an append are retained by identity too.
            let retained = Set(positions.values)
            let inserted = layout.pages.indices.filter { !retained.contains($0) }
            if !inserted.isEmpty {
                updated = try database.inheritVirtualPDFRecords(in: updated, pages: layout.pages, newIndices: inserted,
                                                               geometry: geometry, creating: creating, studySetID: studySetID)
            }
            return updated
        }
        committed = true
        cleanOldCache(for: document, keeping: result.filePath)
        return result
    }

    private func cacheDirectory(for id: String) -> URL {
        let component = UUID(uuidString: id)?.uuidString ?? SHA256.hash(data: Data(id.utf8)).map {
            String(format: "%02x", $0)
        }.joined()
        return database.managedDocumentsDirectory.appendingPathComponent(component, isDirectory: true)
            .appendingPathComponent("VirtualPDF", isDirectory: true)
    }

    private func cleanOldCache(for document: MarginDocument, keeping path: String) {
        let previous = URL(fileURLWithPath: document.filePath).standardizedFileURL
        if document.virtualPDF != nil, document.filePath != path,
           previous.deletingLastPathComponent() == cacheDirectory(for: document.id).standardizedFileURL,
           database.isPathInsideManagedStorage(previous.path) {
            try? FileManager.default.removeItem(at: previous)
        }
    }
}

@MainActor
public extension MarginWorkspaceStore {
    func jumpToVirtualPDFSource(document: MarginDocument, pageIndex: Int) {
        guard let original = MarginVirtualPDFService(database: database).source(of: document, pageIndex: pageIndex) else {
            showToast("原页当前不可用，请检查来源文档")
            return
        }
        if activeDocument?.id == original.document.id && activePageIndex == original.pageIndex {
            showToast("当前页就是来源页")
            return
        }
        if activeStudySet?.documentIDs.contains(original.document.id) == true {
            if let current = activeDocument { recordReadingJump(fromDocID: current.id, fromPage: activePageIndex) }
            selectMountedDocument(original.document.id)
        } else {
            if isDocumentReaderVisible, let current = activeDocument {
                recordReadingJump(fromDocID: current.id, fromPage: activePageIndex)
            }
            openDocument(original.document)
        }
        updateDocumentProgress(documentID: original.document.id, pageIndex: original.pageIndex)
    }

    func showEditedVirtualPDF(_ document: MarginDocument, from route: ActiveWorkspaceRoute) {
        reloadAll()
        guard activeRoute == route else { return }
        if case .studySet = route, activeStudySet?.documentIDs.contains(document.id) == true {
            selectMountedDocument(document.id)
        } else {
            openDocument(document)
        }
    }
}
