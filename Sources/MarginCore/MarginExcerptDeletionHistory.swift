import Foundation

public struct MarginStudyUndoRows: Codable, Equatable, Sendable {
    public static let empty = Self(excerpts: [], nodes: [], annotations: [], frames: [], crossLinks: [], flashcards: [])
    public var excerpts: [Excerpt]
    public var nodes: [MindMapNode]
    public var annotations: [PageAnnotation]
    public var frames: [MindMapFrame]
    public var crossLinks: [CrossLink]
    public var flashcards: [Flashcard]

    public init(excerpts: [Excerpt], nodes: [MindMapNode], annotations: [PageAnnotation], frames: [MindMapFrame], crossLinks: [CrossLink], flashcards: [Flashcard]) {
        self.excerpts = excerpts
        self.nodes = nodes
        self.annotations = annotations
        self.frames = frames
        self.crossLinks = crossLinks
        self.flashcards = flashcards
    }

    public static func read(in db: MarginDatabase, studySetID: String, documentID: String?) -> Self {
        if studySetID.isEmpty, let documentID {
            return Self(excerpts: db.listDocumentExcerpts(documentID: documentID), nodes: [],
                        annotations: db.listDocumentAnnotations(documentID: documentID), frames: [], crossLinks: [], flashcards: [])
        }
        return Self(excerpts: db.listExcerpts(studySetID: studySetID), nodes: db.listNodes(studySetID: studySetID),
                    annotations: db.listAnnotations(studySetID: studySetID), frames: db.listFrames(studySetID: studySetID),
                    crossLinks: db.listCrossLinks(studySetID: studySetID), flashcards: db.listFlashcards(studySetID: studySetID))
    }

    // Retain pre- and post-images only for the rows changed by this operation.
    public mutating func changes(to after: Self) -> Self {
        func changed<T: Identifiable & Equatable>(_ before: inout [T], _ after: [T]) -> [T] {
            let old = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
            let new = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
            before.removeAll { new[$0.id] == $0 }
            return after.filter { old[$0.id] != $0 }
        }
        return Self(excerpts: changed(&excerpts, after.excerpts), nodes: changed(&nodes, after.nodes),
                    annotations: changed(&annotations, after.annotations), frames: changed(&frames, after.frames),
                    crossLinks: changed(&crossLinks, after.crossLinks), flashcards: changed(&flashcards, after.flashcards))
    }

    public func matches(expected: Self, in db: MarginDatabase) -> Bool {
        func matches<T: Identifiable & Equatable>(_ before: [T], _ after: [T], _ get: (String) -> T?) -> Bool where T.ID == String {
            let byID = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
            return Set(before.map(\.id)).union(byID.keys).allSatisfy { get($0) == byID[$0] }
        }
        return matches(excerpts, expected.excerpts, db.getExcerpt) && matches(nodes, expected.nodes, db.getNode)
            && matches(annotations, expected.annotations, db.getAnnotation) && matches(frames, expected.frames, db.getFrame)
            && matches(crossLinks, expected.crossLinks, db.getCrossLink) && matches(flashcards, expected.flashcards, db.getFlashcard)
    }

    public func restore(replacing current: Self, in db: MarginDatabase, includeStudyRecords: Bool) throws {
        let desiredExcerptIDs = Set(self.excerpts.map(\.id))
        for excerpt in current.excerpts where !desiredExcerptIDs.contains(excerpt.id) {
            try db.deleteExcerpt(id: excerpt.id)
        }
        let desiredAnnotations = Set(self.annotations.map(\.id))
        for annotation in current.annotations where !desiredAnnotations.contains(annotation.id) {
            try db.deleteAnnotation(id: annotation.id)
        }
        if includeStudyRecords {
            let desiredNodes = Set(self.nodes.map(\.id))
            for node in current.nodes where !desiredNodes.contains(node.id) {
                try db.deleteNode(id: node.id)
            }
            let desiredFrames = Set(self.frames.map(\.id))
            for frame in current.frames where !desiredFrames.contains(frame.id) {
                try db.deleteFrame(id: frame.id)
            }
            let desiredLinks = Set(self.crossLinks.map(\.id))
            for link in current.crossLinks where !desiredLinks.contains(link.id) {
                try db.deleteCrossLink(id: link.id)
            }
            let desiredCards = Set(self.flashcards.map(\.id))
            for card in current.flashcards where !desiredCards.contains(card.id) {
                try db.deleteFlashcard(id: card.id)
            }
            for node in self.nodes { try db.upsertNode(node) }
            for frame in self.frames { try db.upsertFrame(frame) }
            for link in self.crossLinks { try db.upsertCrossLink(link) }
            for card in self.flashcards { try db.upsertFlashcard(card) }
        }
        // Node deletions can detach excerpt references, so write their final values after all deletes.
        for excerpt in self.excerpts { try db.upsertExcerpt(excerpt) }
        for annotation in self.annotations { try db.upsertAnnotation(annotation) }
    }
}

/// One excerpt deletion and the precise paper association it severed. The paper content stays in its own table.
public struct PDFExcerptDeletionHistory: Codable, Equatable, Sendable {
    public let paperID: String
    public let excerptID: String
    public let previousRevision: Int
    public var expectedRevision: Int
    let reattach: Bool
    let restoreRows: MarginStudyUndoRows
    let expectedRows: MarginStudyUndoRows

    fileprivate struct PaperFence: Codable, Equatable, Sendable {
        let paperID: String
        let excerptID: String
        let previousRevision: Int
        var expectedRevision: Int
    }
    fileprivate var otherPapers: [PaperFence]?
    fileprivate var removedSourceID: String?
    public var deletedExcerptID: String { removedSourceID ?? excerptID }
    fileprivate var fences: [PaperFence] {
        [.init(paperID: paperID, excerptID: excerptID, previousRevision: previousRevision, expectedRevision: expectedRevision)] + (otherPapers ?? [])
    }
    public var restoredCounts: (excerpts: Int, nodes: Int) { (restoreRows.excerpts.count, restoreRows.nodes.count) }

    /// A known history reversal restores the same semantic state at a newer revision. A gap is an external edit.
    public static func rebase<Entry>(in stack: inout [Entry], paperID: String, from old: Int, to new: Int,
                                     note: WritableKeyPath<Entry, PDFExtendedNoteUndoStep?>,
                                     deletion: WritableKeyPath<Entry, Self?>) {
        guard let i = stack.lastIndex(where: {
            $0[keyPath: note]?.id == paperID || $0[keyPath: deletion]?.fences.contains(where: { $0.paperID == paperID }) == true
        }) else { return }
        if stack[i][keyPath: note]?.expectedRevision == old { stack[i][keyPath: note]?.expectedRevision = new }
        if stack[i][keyPath: deletion]?.paperID == paperID {
            if stack[i][keyPath: deletion]?.expectedRevision == old { stack[i][keyPath: deletion]?.expectedRevision = new }
        } else if let j = stack[i][keyPath: deletion]?.otherPapers?.firstIndex(where: { $0.paperID == paperID && $0.expectedRevision == old }) {
            stack[i][keyPath: deletion]?.otherPapers?[j].expectedRevision = new
        }
    }

    public func rebaseOtherPapers<Entry>(in stack: inout [Entry], note: WritableKeyPath<Entry, PDFExtendedNoteUndoStep?>,
                                          deletion: WritableKeyPath<Entry, Self?>) {
        for fence in otherPapers ?? [] {
            Self.rebase(in: &stack, paperID: fence.paperID, from: fence.previousRevision, to: fence.expectedRevision + 1,
                        note: note, deletion: deletion)
        }
    }

}

public extension MarginDatabase {
    func recordingPDFExcerptDeletion(_ excerpt: Excerpt, _ action: () throws -> Void) throws -> PDFExcerptDeletionHistory? {
        try inTransaction {
            let ids = try liveVirtualExcerptIDs(for: excerpt.id)
            let papers = try ids.compactMap { id -> (String, PDFExtendedNote)? in
                try pdfExtendedNote(sourceExcerptID: id).map { (id, $0) }
            }
            guard !papers.isEmpty else { try action(); return nil }
            func rows() -> MarginStudyUndoRows {
                if excerpt.studySetID.isEmpty {
                    var result = MarginStudyUndoRows.empty
                    result.excerpts = ids.compactMap(getExcerpt)
                    return result
                }
                return MarginStudyUndoRows.read(in: self, studySetID: excerpt.studySetID, documentID: excerpt.documentID)
            }
            var before = rows()
            try action()
            let changes = try papers.map { source, old -> PDFExcerptDeletionHistory.PaperFence in
                guard getExcerpt(id: source) == nil, let next = try pdfExtendedNote(id: old.id),
                      next.sourceExcerptID == nil, next.revision == old.revision + 1 else { throw PDFExtendedNoteError.conflict }
                return .init(paperID: old.id, excerptID: source, previousRevision: old.revision, expectedRevision: next.revision)
            }
            let first = changes[0]
            let after = before.changes(to: rows())
            return PDFExcerptDeletionHistory(paperID: first.paperID, excerptID: first.excerptID, previousRevision: first.previousRevision,
                                             expectedRevision: first.expectedRevision, reattach: true, restoreRows: before, expectedRows: after,
                                             otherPapers: changes.count > 1 ? Array(changes.dropFirst()) : nil, removedSourceID: excerpt.id)

        }
    }

    func applyPDFExcerptDeletionUndo(_ step: PDFExcerptDeletionHistory) throws -> PDFExcerptDeletionHistory {
        try inTransaction {
            guard step.restoreRows.matches(expected: step.expectedRows, in: self) else { throw PDFExtendedNoteError.conflict }
            var papers = try step.fences.map { fence -> PDFExtendedNote in
                guard let paper = try pdfExtendedNote(id: fence.paperID), paper.revision == fence.expectedRevision,
                      paper.sourceExcerptID == (step.reattach ? nil : fence.excerptID) else { throw PDFExtendedNoteError.conflict }
                return paper
            }
            let fences = step.fences
            if !step.reattach {
                let known = Set(fences.map(\.paperID))
                for id in try liveVirtualExcerptIDs(for: step.deletedExcerptID) {
                    if let paper = try pdfExtendedNote(sourceExcerptID: id), !known.contains(paper.id) {
                        throw PDFExtendedNoteError.conflict
                    }
                }
                for i in papers.indices {
                    papers[i].sourceExcerptID = nil
                    papers[i] = try savePDFExtendedNote(papers[i])
                }
            }
            try step.restoreRows.restore(replacing: step.expectedRows, in: self, includeStudyRecords: !papers[0].studySetID.isEmpty)
            if step.reattach {
                for i in papers.indices {
                    guard try pdfExtendedNote(sourceExcerptID: fences[i].excerptID) == nil else { throw PDFExtendedNoteError.conflict }
                    papers[i].sourceExcerptID = fences[i].excerptID
                    papers[i] = try savePDFExtendedNote(papers[i])
                }
            }
            let additional = zip(fences.dropFirst(), papers.dropFirst()).map { fence, paper in
                PDFExcerptDeletionHistory.PaperFence(paperID: paper.id, excerptID: fence.excerptID,
                                                     previousRevision: fence.expectedRevision, expectedRevision: paper.revision)
            }
            return PDFExcerptDeletionHistory(paperID: step.paperID, excerptID: step.excerptID, previousRevision: step.expectedRevision,
                                             expectedRevision: papers[0].revision, reattach: !step.reattach,
                                             restoreRows: step.expectedRows, expectedRows: step.restoreRows,
                                             otherPapers: additional.isEmpty ? nil : additional, removedSourceID: step.removedSourceID)

        }
    }
}
