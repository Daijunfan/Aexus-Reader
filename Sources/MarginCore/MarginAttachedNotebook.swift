import Foundation
import PDFKit

public struct AttachedPDFNotebook: Codable, Hashable, Sendable {
    public let sourceDocumentID: String
    public let notebookDocumentID: String
    /// Source page index minus notebook page index.
    public let pageOffset: Int

    public init(sourceDocumentID: String, notebookDocumentID: String, pageOffset: Int = 0) {
        self.sourceDocumentID = sourceDocumentID
        self.notebookDocumentID = notebookDocumentID
        self.pageOffset = pageOffset
    }

    public func sourcePage(for notebookPage: Int) -> Int? {
        let (page, overflow) = notebookPage.addingReportingOverflow(pageOffset)
        return notebookPage >= 0 && !overflow && page >= 0 ? page : nil
    }

    public func notebookPage(for sourcePage: Int) -> Int? {
        let (page, overflow) = sourcePage.subtractingReportingOverflow(pageOffset)
        return sourcePage >= 0 && !overflow && page >= 0 ? page : nil
    }

    fileprivate func anchor(for notebookPage: Int, in source: MarginDocument) -> AttachedNotebookAnchor? {
        guard let page = sourcePage(for: notebookPage), page < source.pageCount else { return nil }
        return AttachedNotebookAnchor(source: source, pageIndex: page)
    }
}

public struct AttachedNotebookAnchor: Codable, Hashable, Sendable {
    public let sourceDocumentID: String
    public let sourcePageIndex: Int
    public let virtualPageID: UUID?

    public init(source: MarginDocument, pageIndex: Int) {
        sourceDocumentID = source.id
        sourcePageIndex = pageIndex
        if let pages = source.virtualPDF?.pages, pages.indices.contains(pageIndex) {
            virtualPageID = pages[pageIndex].id
        } else {
            virtualPageID = nil
        }
    }

    public func page(in source: MarginDocument) -> Int? {
        guard source.id == sourceDocumentID, sourcePageIndex >= 0 else { return nil }
        if let virtualPageID {
            return source.virtualPDF?.pages.firstIndex { $0.id == virtualPageID }
        }
        if let layout = source.virtualPDF {
            return layout.pages.firstIndex { $0.documentID == source.id && $0.pageIndex == sourcePageIndex }
        }
        return sourcePageIndex < source.pageCount ? sourcePageIndex : nil
    }
}

public enum AttachedNotebookError: LocalizedError {
    case unavailable
    case conflictingPair
    case sharedNotebook

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "原文、笔记本或对应书页已不可用"
        case .conflictingPair: return "原文或笔记本已有附属关系，请先解除原来的绑定"
        case .sharedNotebook: return "此笔记本也在其他学习集中，请选择保留笔记本"
        }
    }
}

public extension StudySet {
    func attachedNotebook(forSource id: String) -> AttachedPDFNotebook? {
        attachedNotebooks?.first { $0.sourceDocumentID == id }
    }

    func attachedNotebook(forNotebook id: String) -> AttachedPDFNotebook? {
        attachedNotebooks?.first { $0.notebookDocumentID == id }
    }

    mutating func removeUnavailableAttachedNotebooks() {
        guard attachedNotebooks != nil else { return }
        let mounted = Set(documentIDs)
        attachedNotebooks?.removeAll {
            !mounted.contains($0.sourceDocumentID) || !mounted.contains($0.notebookDocumentID)
        }
        if attachedNotebooks?.isEmpty == true { attachedNotebooks = nil }
    }
}

public extension MarginDatabase {
    @discardableResult
    func bindAttachedNotebook(_ pair: AttachedPDFNotebook, studySetID: String,
                              newNotebook: MarginDocument? = nil, expectedSourcePath: String? = nil) throws -> StudySet {
        try inTransaction {
            guard pair.sourceDocumentID != pair.notebookDocumentID,
                  var study = getStudySet(id: studySetID), !study.isTrashed,
                  study.documentIDs.contains(pair.sourceDocumentID),
                  let source = getDocument(id: pair.sourceDocumentID), source.format == .pdf, !source.isTrashed,
                  expectedSourcePath == nil || source.filePath == expectedSourcePath else {
                throw AttachedNotebookError.unavailable
            }
            if let existing = study.attachedNotebook(forSource: source.id), existing == pair,
               newNotebook == nil, study.documentIDs.contains(pair.notebookDocumentID),
               let notebook = getDocument(id: pair.notebookDocumentID), notebook.format == .pdf, !notebook.isTrashed {
                return study
            }
            if (study.attachedNotebooks ?? []).contains(where: {
                $0.sourceDocumentID == pair.sourceDocumentID || $0.notebookDocumentID == pair.notebookDocumentID
                    || $0.notebookDocumentID == pair.sourceDocumentID || $0.sourceDocumentID == pair.notebookDocumentID
            }) { throw AttachedNotebookError.conflictingPair }

            let notebook: MarginDocument
            if let newNotebook {
                guard newNotebook.id == pair.notebookDocumentID,
                      getDocument(id: newNotebook.id) == nil, newNotebook.format == .pdf,
                      !newNotebook.isTrashed, newNotebook.pageCount == source.pageCount else {
                    throw AttachedNotebookError.unavailable
                }
                notebook = newNotebook
                try upsertDocument(notebook)
                study.documentIDs.append(notebook.id)
            } else {
                guard study.documentIDs.contains(pair.notebookDocumentID),
                      let existing = getDocument(id: pair.notebookDocumentID),
                      existing.format == .pdf, !existing.isTrashed else { throw AttachedNotebookError.unavailable }
                notebook = existing
            }
            guard pair.pageOffset > -notebook.pageCount && pair.pageOffset < source.pageCount else {
                throw AttachedNotebookError.unavailable
            }
            if newNotebook == nil {
                for var annotation in listAnnotations(studySetID: studySetID, documentID: notebook.id) {
                    let anchor = pair.anchor(for: annotation.pageIndex, in: source)
                    if annotation.attachedNotebookAnchor != anchor {
                        annotation.attachedNotebookAnchor = anchor
                        try upsertAnnotation(annotation)
                    }
                }
                for var excerpt in listExcerpts(studySetID: studySetID, documentID: notebook.id) {
                    let anchor = pair.anchor(for: excerpt.pageIndex, in: source)
                    if excerpt.attachedNotebookAnchor != anchor {
                        excerpt.attachedNotebookAnchor = anchor
                        try upsertExcerpt(excerpt)
                    }
                }
            }
            var pairs = study.attachedNotebooks ?? []
            pairs.append(pair)
            study.attachedNotebooks = pairs
            try upsertStudySet(study)
            return study
        }
    }

    func unbindAttachedNotebook(_ pair: AttachedPDFNotebook, studySetID: String, trashNotebook: Bool) throws {
        try inTransaction {
            guard var study = getStudySet(id: studySetID), !study.isTrashed,
                  study.attachedNotebooks?.contains(pair) == true else { throw AttachedNotebookError.unavailable }
            if trashNotebook {
                let isShared = listStudySets(includeTrashed: true).contains {
                    $0.id != studySetID && $0.documentIDs.contains(pair.notebookDocumentID)
                }
                guard !isShared else { throw AttachedNotebookError.sharedNotebook }
                if var document = getDocument(id: pair.notebookDocumentID), !document.isTrashed {
                    document.isTrashed = true
                    try upsertDocument(document)
                }
                study.documentIDs.removeAll { $0 == pair.notebookDocumentID }
                if study.activeDocumentID == pair.notebookDocumentID { study.activeDocumentID = pair.sourceDocumentID }
            }
            study.attachedNotebooks?.removeAll { $0 == pair }
            if study.attachedNotebooks?.isEmpty == true { study.attachedNotebooks = nil }
            try upsertStudySet(study)
        }
    }

    func attachedNotebookAnchor(in study: StudySet, notebookID: String, pageIndex: Int) -> AttachedNotebookAnchor? {
        guard let pair = study.attachedNotebook(forNotebook: notebookID),
              study.documentIDs.contains(pair.sourceDocumentID),
              let source = getDocument(id: pair.sourceDocumentID), !source.isTrashed else { return nil }
        return pair.anchor(for: pageIndex, in: source)
    }
}

@MainActor
public extension MarginWorkspaceStore {
    var attachedNotebookComparison: AttachedPDFNotebook? {
        guard case .studySet(let id) = activeRoute, let study = activeStudySet, study.id == id,
              let primary = activeDocument, !primary.isTrashed,
              let reference = secondaryReferenceDocumentID,
              mountedDocuments.contains(where: { $0.id == reference && !$0.isTrashed }) else { return nil }
        if let pair = study.attachedNotebook(forSource: primary.id), pair.notebookDocumentID == reference { return pair }
        if let pair = study.attachedNotebook(forNotebook: primary.id), pair.sourceDocumentID == reference { return pair }
        return nil
    }

    func attachedComparisonPage(from documentID: String, pageIndex: Int) -> Int? {
        guard let pair = attachedNotebookComparison else { return nil }
        return documentID == pair.sourceDocumentID
            ? pair.notebookPage(for: pageIndex) : pair.sourcePage(for: pageIndex)
    }

    func showAttachedNotebook(_ pair: AttachedPDFNotebook) {
        guard case .studySet(let id) = activeRoute, let study = activeStudySet, study.id == id,
              study.attachedNotebooks?.contains(pair) == true,
              mountedDocuments.contains(where: { $0.id == pair.notebookDocumentID && !$0.isTrashed }) else { return }
        if activeDocument?.id != pair.sourceDocumentID { selectMountedDocument(pair.sourceDocumentID) }
        guard activeDocument?.id == pair.sourceDocumentID else { return }
        secondaryReferenceDocumentID = pair.notebookDocumentID
        if study.viewMode == .mindMapOnly || study.viewMode == .reviewMode {
            updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
        } else if study.viewMode == .outlineOnly {
            updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
        }
    }

    func canFollowAttachedNotebook(notebookID: String) -> Bool {
        guard case .studySet(let id) = activeRoute, let study = activeStudySet, study.id == id,
              let pair = study.attachedNotebook(forNotebook: notebookID) else { return false }
        return mountedDocuments.contains { $0.id == pair.sourceDocumentID && !$0.isTrashed }
    }

    @discardableResult
    func followAttachedNotebookSource(of annotation: PageAnnotation) -> Bool {
        followAttachedNotebookSource(
            studySetID: annotation.studySetID, notebookID: annotation.documentID,
            pageIndex: annotation.pageIndex, anchor: annotation.attachedNotebookAnchor, focus: annotation.rect
        )
    }

    @discardableResult
    func followAttachedNotebookSource(of excerpt: Excerpt) -> Bool {
        followAttachedNotebookSource(
            studySetID: excerpt.studySetID, notebookID: excerpt.documentID,
            pageIndex: excerpt.pageIndex, anchor: excerpt.attachedNotebookAnchor, focus: excerpt.rects.first
        )
    }

    private func followAttachedNotebookSource(
        studySetID: String, notebookID: String, pageIndex: Int, anchor: AttachedNotebookAnchor?, focus: CodableRect?
    ) -> Bool {
        guard activeRoute == .studySet(studySetID: studySetID),
              let study = activeStudySet, study.id == studySetID,
              let pair = study.attachedNotebook(forNotebook: notebookID),
              let source = mountedDocuments.first(where: { $0.id == pair.sourceDocumentID && !$0.isTrashed }) else { return false }
        let page = if let anchor, anchor.sourceDocumentID == source.id {
            anchor.page(in: source)
        } else {
            pair.sourcePage(for: pageIndex)
        }
        guard let page, page < source.pageCount else {
            showToast("这条笔记的原文页已不可用")
            return false
        }
        let highlight = normalizedNotebookFocus(focus, documentID: notebookID, pageIndex: pageIndex)
        if let current = activeDocument, current.id != source.id || page != activePageIndex {
            recordReadingJump(fromDocID: current.id, fromPage: activePageIndex)
        }
        showAttachedNotebook(pair)
        guard activeDocument?.id == source.id else { return false }
        updateDocumentProgress(documentID: source.id, pageIndex: page)
        latestPulseJump = PulseJumpRequest(studySetID: studySetID, documentID: source.id,
                                          pageIndex: page, highlightRect: highlight)
        return true
    }

    private func normalizedNotebookFocus(
        _ focus: CodableRect?, documentID: String, pageIndex: Int
    ) -> CodableRect? {
        guard let focus else { return nil }
        if focus.isNormalized { return focus }
        guard let document = mountedDocuments.first(where: { $0.id == documentID }),
              let pdf = PDFDocument(url: URL(fileURLWithPath: document.filePath)),
              let page = pdf.page(at: pageIndex) else { return nil }
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        return CodableRect(x: (focus.x - box.minX) / box.width, y: (focus.y - box.minY) / box.height,
                           width: focus.width / box.width, height: focus.height / box.height, isNormalized: true)
    }
}
