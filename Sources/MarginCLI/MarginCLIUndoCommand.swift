import Foundation
import CryptoKit
import MarginCore

/// Persistent CLI Undo/Redo snapshot for offline mutations, plus live GUI IPC undo/redo delegation.
public enum MarginCLIUndoCommand {
    private static let undoStackKey = "cli.undo_stack_v1"
    private static let redoStackKey = "cli.redo_stack_v1"
    private static let maxStackDepth = 40

    fileprivate struct WorkbookStep: Codable, Sendable {
        let restoreRevision: Int
        var expectedRevision: Int
        let expectedRows: StudyRows
    }

    fileprivate typealias StudyRows = MarginStudyUndoRows

    fileprivate struct AnnotationStep: Codable, Sendable {
        let id: String
        let expectedDigest: Data?
    }

    fileprivate struct LayoutStep: Codable, Sendable {
        let restore: MindMapLayoutStyle
        let expected: MindMapLayoutStyle
    }

    public struct OfflineUndoSnapshot: Codable, Sendable {
        public let id: String
        public let actionName: String
        public let scope: String
        public let studySetID: String
        public let documentID: String?
        public let capturedAt: Date
        fileprivate var restoreGeneration: String?
        public fileprivate(set) var excerpts: [Excerpt]
        public fileprivate(set) var nodes: [MindMapNode]
        public fileprivate(set) var annotations: [PageAnnotation]
        public fileprivate(set) var frames: [MindMapFrame]
        public fileprivate(set) var crossLinks: [CrossLink]
        public fileprivate(set) var flashcards: [Flashcard]
        fileprivate var workbook: WorkbookStep?
        fileprivate var layout: LayoutStep?
        fileprivate var extendedNote: PDFExtendedNoteUndoStep?
        fileprivate var pdfExcerptDeletion: PDFExcerptDeletionHistory?
        fileprivate var annotationChange: AnnotationStep?
        fileprivate var virtualRows: VirtualExcerptRowChange?
        fileprivate var hasSavedExtendedNote: Bool?
        fileprivate var extendedNoteKey: String { "cli.undo_extended_note.\(id)" }
        fileprivate var rows: StudyRows {
            get {
                StudyRows(excerpts: excerpts, nodes: nodes, annotations: annotations, frames: frames, crossLinks: crossLinks, flashcards: flashcards)
            }
            set {
                excerpts = newValue.excerpts
                nodes = newValue.nodes
                annotations = newValue.annotations
                frames = newValue.frames
                crossLinks = newValue.crossLinks
                flashcards = newValue.flashcards
            }
        }

        // The full map may contain image data. Load its bytes only for the entry being restored.
        fileprivate var workbookKey: String { "cli.undo_workbook.\(id)" }
    }

    public struct UndoStatusPayload: Codable, Sendable {
        public let ok: Bool
        public let mode: String
        public let action: String
        public let message: String
        public let canUndo: Bool
        public let canRedo: Bool
        public let undoCount: Int
        public let redoCount: Int
        public let undoActionName: String?
        public let redoActionName: String?
        public let undoStackNames: [String]
        public let redoStackNames: [String]
        public let excerptCount: Int?
        public let nodeCount: Int?
    }

    /// Captures the current DB state of a study set or standalone document before an offline CLI mutation.
    public static func recordOfflineSnapshot(
        in db: MarginDatabase,
        studySetID: String,
        documentID: String?,
        actionName: String
    ) {
        _ = try? recordOfflineSnapshotChecked(in: db, studySetID: studySetID, documentID: documentID, actionName: actionName)
    }

    static func recordOfflineSnapshotChecked(
        in db: MarginDatabase, studySetID: String, documentID: String?, actionName: String,
        layoutChange: (from: MindMapLayoutStyle, to: MindMapLayoutStyle)? = nil
    ) throws -> String {
        try db.inTransaction {
            var snap = capture(in: db, studySetID: studySetID, documentID: documentID, actionName: actionName)
            if let layoutChange, layoutChange.from != layoutChange.to {
                snap.layout = LayoutStep(restore: layoutChange.from, expected: layoutChange.to)
            }
            try push(snap, in: db)
            return snap.id
        }
    }

    private static func push(_ snapshot: OfflineUndoSnapshot, in db: MarginDatabase) throws {
        var stack = try loadStack(forKey: undoStackKey, in: db)
        try append(snapshot, to: &stack, db: db)
        let discarded = try loadStack(forKey: redoStackKey, in: db)
        for entry in discarded { try discardSavedContent(of: entry, in: db) }
        try saveStack(stack, forKey: undoStackKey, in: db)
        try saveStack([], forKey: redoStackKey, in: db)
    }

    private static func digest(_ annotation: PageAnnotation?) throws -> Data? {
        guard let annotation else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return Data(SHA256.hash(data: try encoder.encode(annotation)))
    }

    /// Ink history owns only the changed annotation, including in a study that mounts several copies of a PDF.
    static func writePDFAnnotation(_ next: PageAnnotation?, replacing previous: PageAnnotation?, in db: MarginDatabase) throws {
        guard let identity = next ?? previous else { return }
        try db.inTransaction {
            guard db.getAnnotation(id: identity.id) == previous else {
                throw MarginCLIError.executionFailed("The annotation changed before this edit could be saved.")
            }
            guard next != previous else { return }
            var rows = StudyRows.empty
            rows.annotations = previous.map { [$0] } ?? []
            let action = previous == nil ? "新建 PDF 批注" : next == nil ? "删除 PDF 批注" : "修改 PDF 批注"
            var entry = capture(in: db, studySetID: identity.studySetID, documentID: identity.studySetID.isEmpty ? identity.documentID : nil,
                                actionName: action, knownRows: rows)
            if let next { try db.upsertAnnotation(next) } else { try db.deleteAnnotation(id: identity.id) }
            entry.annotationChange = AnnotationStep(id: identity.id, expectedDigest: try digest(db.getAnnotation(id: identity.id)))
            try push(entry, in: db)
        }
    }

    @discardableResult
    public static func savePDFExtendedNote(_ note: PDFExtendedNote, in db: MarginDatabase,
                                           actionName: String = "编辑扩展笔记") throws -> PDFExtendedNote {
        try editPDFExtendedNote(note, deleting: false, in: db, actionName: actionName)
    }

    static func extendPDFExcerpt(_ excerpt: Excerpt, mode: PDFExtendedNote.Mode?, text: String?,
                                 expectedRevision: Int?, in db: MarginDatabase) throws -> (note: PDFExtendedNote, created: Bool) {
        try db.inTransaction {
            let result = try db.extendPDFExcerpt(excerpt, mode: mode, text: text, expectedRevision: expectedRevision)
            if let undo = result.undo {
                var entry = capture(in: db, studySetID: excerpt.studySetID,
                                    documentID: excerpt.studySetID.isEmpty ? excerpt.documentID : nil,
                                    actionName: "扩展摘录", knownRows: .empty)
                try storeExtendedNoteStep(undo, on: &entry, in: db)
                try push(entry, in: db)
            }
            return (result.note, result.undo != nil)
        }
    }

    public static func deletePDFExtendedNote(_ note: PDFExtendedNote, in db: MarginDatabase,
                                             actionName: String = "删除扩展笔记") throws {
        _ = try editPDFExtendedNote(note, deleting: true, in: db, actionName: actionName)
    }

    private static func editPDFExtendedNote(_ note: PDFExtendedNote, deleting: Bool, in db: MarginDatabase,
                                            actionName: String) throws -> PDFExtendedNote {
        try db.inTransaction {
            let result = try db.editPDFExtendedNoteWithHistory(note, deleting: deleting)
            var entry = capture(in: db, studySetID: note.studySetID, documentID: note.studySetID.isEmpty ? note.documentID : nil,
                                actionName: actionName, knownRows: .empty)
            try storeExtendedNoteStep(result.undo, on: &entry, in: db)
            try push(entry, in: db)
            return result.note
        }
    }

    private static func storeExtendedNoteStep(_ step: PDFExtendedNoteUndoStep, on entry: inout OfflineUndoSnapshot,
                                              in db: MarginDatabase) throws {
        if let previous = step.previous {
            let bytes = try JSONEncoder().encode(previous)
            try db.setSettingChecked(String(decoding: bytes, as: UTF8.self), forKey: entry.extendedNoteKey)
            entry.hasSavedExtendedNote = true
        }
        entry.extendedNote = step
        entry.extendedNote?.previous = nil
    }

    private static func discardSavedContent(of entry: OfflineUndoSnapshot, in db: MarginDatabase) throws {
        if entry.workbook != nil { try db.removeSetting(forKey: entry.workbookKey) }
        if entry.hasSavedExtendedNote == true { try db.removeSetting(forKey: entry.extendedNoteKey) }
    }

    /// The caller just pushed this excerpt operation's snapshot within the same writer transaction.
    static func recordPDFExcerptDeletion(_ change: PDFExcerptDeletionHistory, for source: Excerpt, in db: MarginDatabase) throws {
        var stack = try loadStack(forKey: undoStackKey, in: db)
        guard var entry = stack.popLast(), entry.studySetID == source.studySetID, change.deletedExcerptID == source.id,
              entry.documentID == (source.studySetID.isEmpty ? source.documentID : nil),
              entry.excerpts.contains(where: { $0.id == source.id }) else {
            throw MarginCLIError.executionFailed("The excerpt deletion has no matching offline undo entry.")
        }
        entry.pdfExcerptDeletion = change
        entry.rows = .empty
        stack.append(entry)
        try saveStack(stack, forKey: undoStackKey, in: db)
    }

    static func finishVirtualRowSnapshot(id: String, studySetID: String, documentID: String?, in db: MarginDatabase) throws {
        guard try db.hasVirtualExcerptHistory(studySetID: studySetID, documentID: documentID) else { return }
        var stack = try loadStack(forKey: undoStackKey, in: db)
        guard var entry = stack.popLast(), entry.id == id else {
            throw MarginCLIError.executionFailed("The edit no longer owns its history entry.")
        }
        guard entry.pdfExcerptDeletion == nil else { return }
        let after: StudyRows
        if let book = entry.workbook {
            after = book.expectedRows
            entry.workbook = WorkbookStep(restoreRevision: book.restoreRevision, expectedRevision: book.expectedRevision, expectedRows: .empty)
        } else {
            after = StudyRows.read(in: db, studySetID: studySetID, documentID: documentID)
        }
        entry.virtualRows = VirtualExcerptRowChange(before: entry.rows, after: after, in: db)
        entry.rows = .empty
        stack.append(entry)
        try saveStack(stack, forKey: undoStackKey, in: db)
    }

    /// The graph writer calls this in the same transaction as snapshot creation and the workbook CAS.
    static func attachWorkbookChange(
        in db: MarginDatabase, studySetID: String, undoID: String,
        previous: (revision: Int, payload: Data), committedRevision: Int
    ) throws {
        var stack = try loadStack(forKey: undoStackKey, in: db)
        guard var entry = stack.popLast(), entry.id == undoID, entry.studySetID == studySetID,
              entry.workbook == nil else {
            throw MarginCLIError.executionFailed("The graph edit has no matching offline undo entry.")
        }
        guard committedRevision == previous.revision + 1,
              try db.studyMindMapRevision(id: studySetID) == committedRevision else {
            throw StudyXmindError.revisionConflict
        }
        try db.setSettingChecked(String(decoding: previous.payload, as: UTF8.self), forKey: entry.workbookKey)
        let expectedRows: StudyRows
        if entry.pdfExcerptDeletion != nil {
            expectedRows = .empty
        } else {
            let after = capture(in: db, studySetID: studySetID, documentID: entry.documentID, actionName: entry.actionName)
            expectedRows = entry.rows.changes(to: after.rows)
        }
        entry.workbook = WorkbookStep(restoreRevision: previous.revision, expectedRevision: committedRevision, expectedRows: expectedRows)
        stack.append(entry)
        try saveStack(stack, forKey: undoStackKey, in: db)
    }

    private static func capture(
        in db: MarginDatabase, studySetID: String, documentID: String?, actionName: String, knownRows: StudyRows? = nil
    ) -> OfflineUndoSnapshot {
        let scope = studySetID.isEmpty ? "document:\(documentID ?? "")" : "studyset:\(studySetID)"
        let rows = knownRows ?? StudyRows.read(in: db, studySetID: studySetID, documentID: documentID)
        var snapshot = OfflineUndoSnapshot(
            id: UUID().uuidString,
            actionName: actionName,
            scope: scope,
            studySetID: studySetID,
            documentID: documentID,
            capturedAt: Date(),
            excerpts: rows.excerpts,
            nodes: rows.nodes,
            annotations: rows.annotations,
            frames: rows.frames,
            crossLinks: rows.crossLinks,
            flashcards: rows.flashcards
        )
        let owner = NotebookVersionOwner(kind: studySetID.isEmpty ? .document : .study, id: studySetID.isEmpty ? documentID ?? "" : studySetID)
        snapshot.restoreGeneration = db.notebookRestoreGeneration(for: owner)
        return snapshot
    }

    public static func runUndo(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter,
        forceLive: Bool = false
    ) throws {
        let offlineOnly = !forceLive && (cmd.boolValue("offline") ?? false)
        if !offlineOnly, let resp = MarginCLILiveAppCommand.sendLiveCommand("undo", socketPath: socketPath) {
            try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
            return
        }
        if forceLive {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to perform live undo.")
        }
        try performOfflineUndoOrRedo(isRedo: false, db: db, cmd: cmd, fmt: fmt)
    }

    public static func runRedo(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter,
        forceLive: Bool = false
    ) throws {
        let offlineOnly = !forceLive && (cmd.boolValue("offline") ?? false)
        if !offlineOnly, let resp = MarginCLILiveAppCommand.sendLiveCommand("redo", socketPath: socketPath) {
            try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
            return
        }
        if forceLive {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to perform live redo.")
        }
        try performOfflineUndoOrRedo(isRedo: true, db: db, cmd: cmd, fmt: fmt)
    }

    public static func runUndoStatus(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        socketPath: String,
        fmt: MarginCLIFormatter,
        forceLive: Bool = false
    ) throws {
        let offlineOnly = !forceLive && (cmd.boolValue("offline") ?? false)
        if !offlineOnly, let resp = MarginCLILiveAppCommand.sendLiveCommand("undo-status", socketPath: socketPath) {
            try MarginCLICommandsReviewExportUI.emitIPCResponse(resp, socketPath: socketPath, fmt: fmt)
            return
        }
        if forceLive {
            throw MarginCLIError.ipcUnavailable("No live app at \(socketPath) to inspect undo status.")
        }
        let (uStack, rStack) = try db.withReadSnapshot {
            (try loadStack(forKey: undoStackKey, in: db), try loadStack(forKey: redoStackKey, in: db))
        }
        let payload = UndoStatusPayload(
            ok: true,
            mode: "offline",
            action: "undo-status",
            message: "Offline CLI undo stack: \(uStack.count) undoable, \(rStack.count) redoable",
            canUndo: !uStack.isEmpty,
            canRedo: !rStack.isEmpty,
            undoCount: uStack.count,
            redoCount: rStack.count,
            undoActionName: uStack.last?.actionName,
            redoActionName: rStack.last?.actionName,
            undoStackNames: uStack.map(\.actionName),
            redoStackNames: rStack.map(\.actionName),
            excerptCount: nil,
            nodeCount: nil
        )
        try fmt.emitObject(
            payload,
            quietId: "\(uStack.count):\(rStack.count)",
            title: "Undo / Redo Status (Offline CLI)",
            fields: [
                ("Can Undo", payload.canUndo ? "Yes (\(payload.undoCount) — \(payload.undoActionName ?? ""))" : "No"),
                ("Can Redo", payload.canRedo ? "Yes (\(payload.redoCount) — \(payload.redoActionName ?? ""))" : "No")
            ]
        )
    }

    private static func performOfflineUndoOrRedo(
        isRedo: Bool,
        db: MarginDatabase,
        cmd: MarginCLIParsedCommand,
        fmt: MarginCLIFormatter
    ) throws {
        let (entry, uStack, rStack) = try db.inTransaction {
            let sourceKey = isRedo ? redoStackKey : undoStackKey
            let targetKey = isRedo ? undoStackKey : redoStackKey
            var source = try loadStack(forKey: sourceKey, in: db)
            var target = try loadStack(forKey: targetKey, in: db)
            guard let entry = source.popLast() else {
                throw MarginCLIError.executionFailed(isRedo ? "Nothing to redo in offline CLI history." : "Nothing to undo in offline CLI history.")
            }

            var knownRows: StudyRows? = (entry.extendedNote != nil || entry.pdfExcerptDeletion != nil || entry.virtualRows != nil) ? .empty : entry.workbook?.expectedRows
            if let step = entry.annotationChange {
                let current = db.getAnnotation(id: step.id)
                guard try digest(current) == step.expectedDigest else {
                    throw MarginCLIError.executionFailed("This annotation has been edited since the saved history entry.")
                }
                knownRows = .empty
                knownRows?.annotations = current.map { [$0] } ?? []
            }
            var inverse = capture(in: db, studySetID: entry.studySetID, documentID: entry.documentID, actionName: entry.actionName, knownRows: knownRows)
            if let change = entry.virtualRows {
                inverse.virtualRows = try change.apply(in: db, studySetID: entry.studySetID, documentID: entry.documentID)
            } else if knownRows == nil {
                try db.verifyLegacyVirtualExcerptRestore(entry.excerpts, replacing: inverse.excerpts)
            }
            if let step = entry.annotationChange {
                inverse.annotationChange = AnnotationStep(id: step.id, expectedDigest: try digest(entry.annotations.first))
            }
            if let deletion = entry.pdfExcerptDeletion {
                let opposite = try db.applyPDFExcerptDeletionUndo(deletion)
                inverse.pdfExcerptDeletion = opposite
                PDFExcerptDeletionHistory.rebase(in: &source, paperID: deletion.paperID, from: deletion.previousRevision,
                                                 to: opposite.expectedRevision, note: \.extendedNote, deletion: \.pdfExcerptDeletion)
                deletion.rebaseOtherPapers(in: &source, note: \.extendedNote, deletion: \.pdfExcerptDeletion)
            }
            if var step = entry.extendedNote {
                if entry.hasSavedExtendedNote == true {
                    guard let raw = db.getSetting(forKey: entry.extendedNoteKey) else {
                        throw MarginCLIError.executionFailed("The saved content for this extended note is missing.")
                    }
                    step.previous = try JSONDecoder().decode(PDFExtendedNote.self, from: Data(raw.utf8))
                    try db.removeSetting(forKey: entry.extendedNoteKey)
                }
                let opposite = try db.applyPDFExtendedNoteUndo(step)
                try storeExtendedNoteStep(opposite, on: &inverse, in: db)
                PDFExcerptDeletionHistory.rebase(in: &source, paperID: step.id, from: step.previousRevision,
                                                 to: opposite.expectedRevision, note: \.extendedNote, deletion: \.pdfExcerptDeletion)
            }
            if let layout = entry.layout {
                guard var study = db.getStudySet(id: entry.studySetID), study.layoutStyle == layout.expected else {
                    throw MarginCLIError.executionFailed("The study layout changed since this history entry was created.")
                }
                study.layoutStyle = layout.restore
                try db.upsertStudySet(study)
                inverse.layout = LayoutStep(restore: layout.expected, expected: layout.restore)
            }
            if let step = entry.workbook {
                guard let current = try db.studyMindMap(id: entry.studySetID), current.revision == step.expectedRevision else {
                    throw StudyXmindError.revisionConflict
                }
                guard entry.rows.matches(expected: step.expectedRows, in: db) else {
                    throw MarginCLIError.executionFailed("A linked study record changed since this map edit.")
                }
                guard let saved = db.getSetting(forKey: entry.workbookKey) else {
                    throw MarginCLIError.executionFailed("The saved workbook for this history entry is missing.")
                }
                guard let revision = try db.saveStudyMindMap(id: entry.studySetID, payload: Data(saved.utf8), expectedRevision: current.revision) else {
                    throw StudyXmindError.revisionConflict
                }
                inverse.workbook = WorkbookStep(restoreRevision: current.revision, expectedRevision: revision, expectedRows: entry.rows)
                try db.setSettingChecked(String(decoding: current.payload, as: UTF8.self), forKey: inverse.workbookKey)
                try db.removeSetting(forKey: entry.workbookKey)

                // Undo/redo restores an earlier state at a new revision. Only a directly connected
                // earlier step can follow it. A gap means another writer edited the workbook.
                if let next = source.lastIndex(where: { $0.studySetID == entry.studySetID && $0.workbook != nil }),
                   source[next].workbook?.expectedRevision == step.restoreRevision {
                    source[next].workbook?.expectedRevision = revision
                }
            }
            try entry.rows.restore(replacing: inverse.rows, in: db, includeStudyRecords: !entry.studySetID.isEmpty)
            try append(inverse, to: &target, db: db)
            try saveStack(source, forKey: sourceKey, in: db)
            try saveStack(target, forKey: targetKey, in: db)
            return isRedo ? (entry, target, source) : (entry, source, target)
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

        let actionLabel = isRedo ? "redo" : "undo"
        let restored = entry.virtualRows?.before ?? entry.rows
        let counts = entry.pdfExcerptDeletion?.restoredCounts ?? (excerpts: restored.excerpts.count, nodes: restored.nodes.count)
        let payload = UndoStatusPayload(
            ok: true,
            mode: "offline",
            action: actionLabel,
            message: "\(isRedo ? "Redid" : "Undid") '\(entry.actionName)' in \(entry.scope)",
            canUndo: !uStack.isEmpty,
            canRedo: !rStack.isEmpty,
            undoCount: uStack.count,
            redoCount: rStack.count,
            undoActionName: uStack.last?.actionName,
            redoActionName: rStack.last?.actionName,
            undoStackNames: uStack.map(\.actionName),
            redoStackNames: rStack.map(\.actionName),
            excerptCount: counts.excerpts,
            nodeCount: counts.nodes
        )
        try fmt.emitObject(
            payload,
            quietId: entry.id,
            title: isRedo ? "Offline Redo Complete" : "Offline Undo Complete",
            fields: [
                ("Action", entry.actionName),
                ("Scope", entry.scope),
                ("Restored Excerpts", "\(counts.excerpts)"),
                ("Restored Nodes", "\(counts.nodes)"),
                ("Remaining Undo / Redo", "\(uStack.count) / \(rStack.count)")
            ]
        )
    }

    private static func append(_ entry: OfflineUndoSnapshot, to stack: inout [OfflineUndoSnapshot], db: MarginDatabase) throws {
        stack.append(entry)
        let extra = stack.count - maxStackDepth
        guard extra > 0 else { return }
        for discarded in stack.prefix(extra) { try discardSavedContent(of: discarded, in: db) }
        stack.removeFirst(extra)
    }

    private static func loadStack(forKey key: String, in db: MarginDatabase) throws -> [OfflineUndoSnapshot] {
        guard let raw = db.getSetting(forKey: key) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let entries = try decoder.decode([OfflineUndoSnapshot].self, from: Data(raw.utf8))
        var generations: [NotebookVersionOwner: String] = [:]
        return entries.filter { entry in
            let owner = NotebookVersionOwner(kind: entry.studySetID.isEmpty ? .document : .study,
                                             id: entry.studySetID.isEmpty ? entry.documentID ?? "" : entry.studySetID)
            if generations[owner] == nil { generations[owner] = db.notebookRestoreGeneration(for: owner) ?? "" }
            return (entry.restoreGeneration ?? "") == generations[owner]
        }
    }

    private static func saveStack(_ stack: [OfflineUndoSnapshot], forKey key: String, in db: MarginDatabase) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(stack)
        try db.setSettingChecked(String(decoding: data, as: UTF8.self), forKey: key)
    }
}
