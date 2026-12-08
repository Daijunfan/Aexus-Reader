import Foundation
import PDFKit
import MindMapCore

struct PDFExtendedNoteCapture: Codable, Equatable, Sendable {
    struct MapTopic: Codable, Equatable, Sendable {
        let sheet: UUID
        let parent: UUID
        let index: Int
        let topic: Topic
        let parentWasCollapsed: Bool
    }

    let excerpt: Excerpt
    let node: MindMapNode?
    let mapTopic: MapTopic?
}

public extension AexusDatabase {
    /// Return the existing paper untouched. A returned undo step always denotes an insertion.
    func extendPDFExcerpt(_ excerpt: Excerpt, mode: PDFExtendedNote.Mode? = nil, text: String? = nil,
                          anchor: CodablePoint? = nil, expectedRevision: Int? = nil) throws
        -> (note: PDFExtendedNote, undo: PDFExtendedNoteUndoStep?) {
        try inTransaction {
            guard let saved = getExcerpt(id: excerpt.id), saved.documentID == excerpt.documentID,
                  saved.studySetID == excerpt.studySetID, saved.pageIndex == excerpt.pageIndex,
                  let doc = getDocument(id: saved.documentID), !doc.isTrashed, doc.format == .pdf,
                  (0..<doc.pageCount).contains(saved.pageIndex) else { throw PDFExtendedNoteError.unavailableOwner }
            if !saved.studySetID.isEmpty {
                guard let set = getStudySet(id: saved.studySetID), !set.isTrashed, set.documentIDs.contains(doc.id) else {
                    throw PDFExtendedNoteError.unavailableOwner
                }
            }
            if let existing = try pdfExtendedNote(sourceExcerptID: saved.id) {
                guard expectedRevision == nil || expectedRevision == existing.revision else { throw PDFExtendedNoteError.conflict }
                return (existing, nil)
            }
            guard expectedRevision == nil || expectedRevision == 0 else { throw PDFExtendedNoteError.conflict }
            let location = try anchor ?? Self.paperAnchor(for: saved, document: doc)
            let resolved = try mode ?? PDFExtendedNote.defaultMode(in: self)
            let blocks = text.flatMap { $0.isEmpty ? nil : [CommentBlock(content: $0)] } ?? []
            let note = PDFExtendedNote(documentID: doc.id, studySetID: saved.studySetID, pageIndex: saved.pageIndex,
                                       anchor: location, mode: resolved, blocks: blocks, sourceExcerptID: saved.id)
            let change = try editPDFExtendedNoteWithHistory(note)
            // Return the same stored date precision on the first call and on reopen.
            guard let persisted = try pdfExtendedNote(id: note.id) else { throw PDFExtendedNoteError.conflict }
            return (persisted, change.undo)
        }
    }

    private static func paperAnchor(for excerpt: Excerpt, document: AexusDocument) throws -> CodablePoint {
        guard let pdf = PDFDocument(url: URL(fileURLWithPath: document.filePath)), let page = pdf.page(at: excerpt.pageIndex) else {
            throw PDFExtendedNoteError.unavailableOwner
        }
        let media = page.bounds(for: .mediaBox), crop = page.bounds(for: .cropBox)
        guard media.width > 0, media.height > 0 else { throw PDFExtendedNoteError.invalidContents }
        var rects = excerpt.rects.map { rect in
            rect.isNormalized ? CGRect(x: media.minX + media.width * rect.x, y: media.minY + media.height * rect.y,
                                       width: rect.width * media.width, height: rect.height * media.height) : rect.cgRect
        }
        // Older text captures can lack geometry. Recover only an unambiguous on-page match.
        if rects.isEmpty, !excerpt.text.isEmpty, let string = page.string as NSString? {
            let match = string.range(of: excerpt.text)
            if match.location != NSNotFound {
                let rest = NSRange(location: NSMaxRange(match), length: string.length - NSMaxRange(match))
                if string.range(of: excerpt.text, options: [], range: rest).location == NSNotFound,
                   let selection = page.selection(for: match) { rects = selection.selectionsByLine().map { $0.bounds(for: page) } }
            }
        }
        let visible = rects.map { $0.standardized.intersection(crop).intersection(media) }.filter { !$0.isNull && !$0.isEmpty }
        let rotation = (page.rotation % 360 + 360) % 360
        func lowerEdge(_ r: CGRect) -> (distance: CGFloat, point: CGPoint) {
            switch rotation {
            case 90: return (r.maxX, .init(x: r.maxX, y: r.midY))
            case 180: return (r.maxY, .init(x: r.midX, y: r.maxY))
            case 270: return (-r.minX, .init(x: r.minX, y: r.midY))
            default: return (-r.minY, .init(x: r.midX, y: r.minY))
            }
        }
        guard let point = visible.map(lowerEdge).max(by: { $0.distance < $1.distance })?.point else {
            throw PDFExtendedNoteError.missingSelection
        }
        return .init(x: (point.x - media.minX) / media.width, y: (point.y - media.minY) / media.height)
    }
}

extension AexusDatabase {
    /// The capture and its optional native topic are created under the same SQLite write lock as the paper.
    func capturePDFSelection(_ proposed: Excerpt, node: MindMapNode?, mode: PDFExtendedNote.Mode?, anchor: CodablePoint?) throws
        -> (note: PDFExtendedNote, undo: PDFExtendedNoteUndoStep, excerpt: Excerpt) {
        try inTransaction {
            var excerpt = proposed
            var mapTopic: PDFExtendedNoteCapture.MapTopic?
            if let node {
                let snapshot = try StudyMindMapMigration.openWorkbook(studyID: excerpt.studySetID, database: self)
                var book = snapshot.workbook
                let primarySheet = book.storedActiveSheetIndex
                let parent = node.parentID.flatMap { owner in
                    ([primarySheet] + book.sheets.indices.filter { $0 != primarySheet }).lazy.compactMap { index in
                        StudyMindMapMigration.legacyTopicID(owner, in: book.sheets[index]).map { (index, $0) }
                    }.first
                } ?? (primarySheet, book.sheets[primarySheet].root.id)
                guard let before = book.sheets[parent.0].find(parent.1) else { throw PDFExtendedNoteError.invalidContents }
                let existing = Set(book.sheets.flatMap { $0.allTopics.map(\.id) })
                let topic = StudyMindMapMigration.makeCaptureTopic(excerpt, legacyID: node.id, existingIDs: existing)
                mapTopic = .init(sheet: book.sheets[parent.0].id, parent: parent.1, index: before.children.count,
                                 topic: topic, parentWasCollapsed: before.collapsed)
                book.sheets[parent.0].update(parent.1) { $0.children.append(topic); $0.collapsed = false }
                var seen = StudyMindMapMigration.captureIDs(in: book)
                seen.insert(excerpt.id)
                StudyMindMapMigration.recordCaptures(seen, in: &book)
                try StudyMindMapMigration.saveCommandWorkbook(book, studyID: excerpt.studySetID, expectedRevision: snapshot.revision, database: self)
                excerpt.linkedNodeID = node.id
                try upsertNode(node)
            }
            if let study = getStudySet(id: excerpt.studySetID) {
                excerpt.attachedNotebookAnchor = attachedNotebookAnchor(in: study, notebookID: excerpt.documentID, pageIndex: excerpt.pageIndex)
            }
            try upsertExcerpt(excerpt)
            let saved = try extendPDFExcerpt(excerpt, mode: mode, anchor: anchor)
            guard var step = saved.undo, let stored = getExcerpt(id: excerpt.id) else { throw PDFExtendedNoteError.conflict }
            step.capture = .init(excerpt: stored, node: node.flatMap { getNode(id: $0.id) }, mapTopic: mapTopic)
            return (saved.note, step, stored)
        }
    }

    func replayPDFCapture(_ capture: PDFExtendedNoteCapture, restoring: Bool) throws {
        let excerpt = capture.excerpt
        let current = getExcerpt(id: excerpt.id)
        guard restoring ? current == nil : current == excerpt else { throw PDFExtendedNoteError.conflict }
        if !restoring {
            for id in try liveVirtualExcerptIDs(for: excerpt.id) where id != excerpt.id {
                if try pdfExtendedNote(sourceExcerptID: id) != nil { throw PDFExtendedNoteError.conflict }
            }
        }
        if let node = capture.node {
            let existing = getNode(id: node.id)
            guard restoring ? existing == nil : existing == node else { throw PDFExtendedNoteError.conflict }
        }
        if let inserted = capture.mapTopic {
            guard let saved = try studyMindMap(id: excerpt.studySetID) else { throw PDFExtendedNoteError.conflict }
            var book = try StudyMindMapMigration.decodeWorkbook(saved.payload)
            guard let i = book.sheets.firstIndex(where: { $0.id == inserted.sheet }),
                  let parent = book.sheets[i].find(inserted.parent) else { throw PDFExtendedNoteError.conflict }
            var seen = StudyMindMapMigration.captureIDs(in: book)
            if restoring {
                guard !book.sheets.contains(where: { $0.find(inserted.topic.id) != nil }) else { throw PDFExtendedNoteError.conflict }
                book.sheets[i].update(inserted.parent) {
                    $0.children.insert(inserted.topic, at: min(inserted.index, $0.children.count))
                    $0.collapsed = false
                }
                seen.insert(excerpt.id)
            } else {
                guard let actual = parent.children.first(where: { $0.id == inserted.topic.id }), actual == inserted.topic,
                      !book.sheets[i].relationships.contains(where: { $0.source == actual.id || $0.target == actual.id }),
                      !book.sheets[i].boundaries.contains(where: { $0.topics.contains(actual.id) }),
                      !book.sheets[i].summaries.contains(where: { $0.topics.contains(actual.id) }) else {
                    throw PDFExtendedNoteError.conflict
                }
                book.sheets[i].update(inserted.parent) {
                    $0.children.removeAll { $0.id == actual.id }
                    if inserted.parentWasCollapsed, $0.children.count == inserted.index { $0.collapsed = true }
                }
                seen.remove(excerpt.id)
            }
            StudyMindMapMigration.recordCaptures(seen, in: &book)
            try StudyMindMapMigration.saveCommandWorkbook(book, studyID: excerpt.studySetID, expectedRevision: saved.revision, database: self)
        }
        if restoring {
            if let node = capture.node { try upsertNode(node) }
            try upsertExcerpt(excerpt)
        } else {
            try deleteExcerpt(id: excerpt.id)
            if let node = capture.node { try deleteNode(id: node.id) }
        }
    }
}

public extension AexusWorkspaceStore {
    func extendPDFExcerpt(_ excerpt: Excerpt, mode: PDFExtendedNote.Mode? = nil, text: String? = nil,
                          anchor: CodablePoint? = nil) throws -> PDFExtendedNote {
        guard readerAnnotationStudySetID == excerpt.studySetID, activeDocument?.id == excerpt.documentID else {
            throw PDFExtendedNoteError.unavailableOwner
        }
        let result = try performMutation {
            try database.extendPDFExcerpt(excerpt, mode: mode ?? pdfExtendedDefaultMode, text: text, anchor: anchor)
        }
        if let undo = result.undo { AexusUndoManager.shared.recordPDFExtendedNote(undo, in: self, actionName: "扩展摘录") }
        updatePDFExtendedNote(id: result.note.id, value: result.note)
        return result.note
    }

    func extendPDFSelection(documentID: String, pageIndex: Int, kind: ExcerptKind, text: String, ocrText: String? = nil,
                            imagePath: String? = nil, rects: [CodableRect], colorIndex: Int? = nil,
                            textGeometryAnchor: ReaderTextGeometryAnchor? = nil, mode: PDFExtendedNote.Mode? = nil,
                            anchor: CodablePoint? = nil) throws -> (excerpt: Excerpt, note: PDFExtendedNote) {
        guard let owner = readerAnnotationStudySetID, activeDocument?.id == documentID,
              [.text, .rectImage, .ocrText, .lassoImage].contains(kind) else { throw PDFExtendedNoteError.unavailableOwner }
        let excerpt = Excerpt(studySetID: owner, documentID: documentID, pageIndex: pageIndex, kind: kind, text: text,
                              ocrText: ocrText, imagePath: imagePath, rects: rects, colorIndex: colorIndex ?? activeColorIndex,
                              textGeometryAnchor: textGeometryAnchor)
        let study = owner.isEmpty ? nil : activeStudySet
        let node = study.flatMap { owner in
            owner.autoAddToMindMap ? prepareReaderCaptureNode(for: excerpt, insertAsChild: owner.autoInsertAsChild) : nil
        }
        let result = try performMutation {
            try database.capturePDFSelection(excerpt, node: node, mode: mode ?? pdfExtendedDefaultMode, anchor: anchor)
        }
        AexusUndoManager.shared.recordPDFExtendedNote(result.undo, in: self, actionName: "创建摘录留白")
        if let study { reloadActiveStudySetContents(for: study) } else { reloadActiveDocumentContents() }
        if let node { focusedNodeID = node.id; selectedNodeIDs = [node.id] }
        return (result.excerpt, result.note)
    }
}
