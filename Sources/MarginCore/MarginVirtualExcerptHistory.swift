import Foundation

/// A committed reader edit in a scope with synchronized excerpts. The two row sets contain only changes.
public struct VirtualExcerptRowChange: Codable, Equatable, Sendable {
    public let before: MarginStudyUndoRows
    public let after: MarginStudyUndoRows
    fileprivate var occurrences: [String:[Int:UUID]]

    public init(before initial: MarginStudyUndoRows, after final: MarginStudyUndoRows, in db: MarginDatabase) {
        var previous = initial
        after = previous.changes(to: final)
        before = previous
        var pages: [String:Set<Int>] = [:]
        for row in before.excerpts + after.excerpts { pages[row.documentID, default: []].insert(row.pageIndex) }
        for row in before.annotations + after.annotations { pages[row.documentID, default: []].insert(row.pageIndex) }
        occurrences = [:]
        for (id, indices) in pages {
            guard let layout = db.getDocument(id: id)?.virtualPDF?.pages else { continue }
            for index in indices where layout.indices.contains(index) { occurrences[id, default: [:]][index] = layout[index].id }
        }
    }

    private init(before: MarginStudyUndoRows, after: MarginStudyUndoRows, occurrences: [String:[Int:UUID]]) {
        self.before = before
        self.after = after
        self.occurrences = occurrences
    }

    public func apply(in db: MarginDatabase, studySetID: String, documentID: String?) throws -> Self {
        try db.inTransaction {
            if studySetID.isEmpty {
                guard let documentID, let doc = db.getDocument(id: documentID), !doc.isTrashed else { throw ReaderExcerptMutationError.wrongOwner }
            } else {
                guard let study = db.getStudySet(id: studySetID), !study.isTrashed else { throw ReaderExcerptMutationError.wrongOwner }
            }
            for (id, anchors) in occurrences {
                guard let layout = db.getDocument(id: id)?.virtualPDF?.pages,
                      anchors.allSatisfy({ layout.indices.contains($0.key) && layout[$0.key].id == $0.value }) else {
                    throw ReaderExcerptMutationError.changed
                }
            }
            guard before.matches(expected: after, in: db) else { throw ReaderExcerptMutationError.changed }
            let retained = Set(before.excerpts.map(\.id))
            for row in after.excerpts where !retained.contains(row.id) {
                for member in try db.liveVirtualExcerptIDs(for: row.id) {
                    if try db.pdfExtendedNote(sourceExcerptID: member) != nil { throw PDFExtendedNoteError.conflict }
                }
            }
            try before.restore(replacing: after, in: db, includeStudyRecords: !studySetID.isEmpty)
            return Self(before: after, after: before, occurrences: occurrences)
        }
    }
}

public extension MarginWorkspaceStore {
    internal func recordingVirtualExcerptRows<T>(for snapshot: StudySetUndoSnapshot?, _ write: () throws -> T) throws -> (T, VirtualExcerptRowChange?) {
        guard let snapshot else { return (try database.inTransaction(write), nil) }
        return try database.recordingVirtualExcerptRows(studySetID: snapshot.studySetID, documentID: snapshot.documentID, write)
    }
}

public extension MarginDatabase {
    func hasVirtualExcerptHistory(studySetID: String, documentID: String?) throws -> Bool {
        if let documentID, studySetID.isEmpty {
            for (table, column) in [("virtual_excerpt_pages","source_doc"), ("virtual_excerpt_pages","destination_doc"), ("virtual_excerpt_members","document_id")] {
                if try !virtualExcerptSQL("SELECT 1 FROM \(table) WHERE \(column)=? AND study_set_id=? LIMIT 1", [documentID,studySetID]).isEmpty { return true }
            }
            return false
        }
        return try !virtualExcerptSQL("SELECT 1 FROM virtual_excerpt_pages WHERE study_set_id=? LIMIT 1", [studySetID]).isEmpty
            || !virtualExcerptSQL("SELECT 1 FROM virtual_excerpt_members WHERE study_set_id=? LIMIT 1", [studySetID]).isEmpty
    }

    func recordingVirtualExcerptRows<T>(studySetID: String, documentID: String?, _ write: () throws -> T) throws -> (T, VirtualExcerptRowChange?) {
        try inTransaction {
            guard try hasVirtualExcerptHistory(studySetID: studySetID, documentID: documentID) else { return (try write(), nil) }
            let before = MarginStudyUndoRows.read(in: self, studySetID: studySetID, documentID: documentID)
            let value = try write()
            let after = MarginStudyUndoRows.read(in: self, studySetID: studySetID, documentID: documentID)
            return (value, VirtualExcerptRowChange(before: before, after: after, in: self))
        }
    }

    /// Older whole-scope snapshots cannot distinguish an intentional write from a later synchronized capture.
    func verifyLegacyVirtualExcerptRestore(_ desired: [Excerpt], replacing current: [Excerpt]) throws {
        let old = Dictionary(uniqueKeysWithValues: desired.map { ($0.id, $0) })
        let present = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let changed = Set(old.keys).union(present.keys).filter { old[$0] != present[$0] }
        let ids = Array(changed)
        for offset in stride(from: 0, to: ids.count, by: 300) {
            let batch = Array(ids[offset..<min(offset + 300, ids.count)])
            let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
            if try !virtualExcerptSQL("SELECT 1 FROM virtual_excerpt_members WHERE excerpt_id IN (\(marks)) LIMIT 1", batch).isEmpty {
                throw ReaderExcerptMutationError.changed
            }
        }
    }
}
