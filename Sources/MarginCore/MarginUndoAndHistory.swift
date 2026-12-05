import Foundation
import SwiftUI

// MARK: - Scoped Study / Document Snapshot Undo and Redo

/// A single document-local TOC setting change, not a snapshot of unrelated preferences.
public struct DocumentTOCUndoChange: Codable, Equatable, Sendable {
    public let documentID: String
    public let beforeValue: String?
    public let afterValue: String?

    public init(documentID: String, beforeValue: String?, afterValue: String?) {
        self.documentID = documentID
        self.beforeValue = beforeValue
        self.afterValue = afterValue
    }
}

public struct StudySetUndoSnapshot: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let studySetID: String
    /// Non-nil only for a standalone document snapshot; never a synthetic StudySet.
    public let documentID: String?
    public let actionName: String
    public let capturedAt: Date
    public let studySet: StudySet?
    public let nodes: [MindMapNode]
    public let excerpts: [Excerpt]
    /// Optional so snapshots encoded before document undo remain decodable.
    public let annotations: [PageAnnotation]?
    public let frames: [MindMapFrame]
    public let crossLinks: [CrossLink]
    public let flashcards: [Flashcard]?
    public let focusedNodeID: String?
    public let selectedNodeIDs: Set<String>
    public let activeChildMindMapOwnerID: String?
    public let focusedBranchNodeID: String?
    /// Optional typed command marker; older table-only snapshots decode with nil.
    public let documentTOCChange: DocumentTOCUndoChange?
    public var restoreGeneration: String?
    public var pdfExtendedNoteChange: PDFExtendedNoteUndoStep?
    public var pdfExcerptDeletion: PDFExcerptDeletionHistory?
    public var virtualRows: VirtualExcerptRowChange?
    public let documentInkLayers: ReaderInkLayerState?

    public init(
        id: UUID = UUID(),
        studySetID: String,
        actionName: String,
        capturedAt: Date = Date(),
        studySet: StudySet?,
        nodes: [MindMapNode],
        excerpts: [Excerpt],
        frames: [MindMapFrame],
        crossLinks: [CrossLink],
        flashcards: [Flashcard]? = nil,
        focusedNodeID: String?,
        selectedNodeIDs: Set<String>,
        activeChildMindMapOwnerID: String?,
        focusedBranchNodeID: String? = nil,
        documentID: String? = nil,
        annotations: [PageAnnotation]? = nil,
        documentTOCChange: DocumentTOCUndoChange? = nil,
        documentInkLayers: ReaderInkLayerState? = nil,
        pdfExtendedNoteChange: PDFExtendedNoteUndoStep? = nil
    ) {
        self.id = id
        self.studySetID = studySetID
        self.documentID = documentID
        self.actionName = actionName
        self.capturedAt = capturedAt
        self.studySet = studySet
        self.nodes = nodes
        self.excerpts = excerpts
        self.annotations = annotations
        self.frames = frames
        self.crossLinks = crossLinks
        self.flashcards = flashcards
        self.focusedNodeID = focusedNodeID
        self.selectedNodeIDs = selectedNodeIDs
        self.activeChildMindMapOwnerID = activeChildMindMapOwnerID
        self.focusedBranchNodeID = focusedBranchNodeID
        self.documentTOCChange = documentTOCChange
        self.documentInkLayers = documentInkLayers
        self.pdfExtendedNoteChange = pdfExtendedNoteChange
    }

    fileprivate func currentGeneration(_ db: MarginDatabase) -> String {
        let owner = NotebookVersionOwner(kind: documentID == nil ? .study : .document, id: documentID ?? studySetID)
        return db.notebookRestoreGeneration(for: owner) ?? ""
    }

    fileprivate func tagged(_ db: MarginDatabase) -> Self {
        var entry = self
        entry.restoreGeneration = currentGeneration(db)
        return entry
    }

    fileprivate func verifyGeneration(_ db: MarginDatabase) throws {
        guard (restoreGeneration ?? "") == currentGeneration(db) else {
            throw NotebookVersionStateError.conflict("此笔记本已恢复到历史版本，请重新读取当前内容")
        }
    }

    /// This key is used only by in-memory history dictionaries.
    public var ownerKey: String {
        documentID.map { "document:\($0)" } ?? studySetID
    }
}

@MainActor
public final class MarginUndoManager: ObservableObject {
    public static let shared = MarginUndoManager()

    @Published public private(set) var undoStacks: [String: [StudySetUndoSnapshot]] = [:]
    @Published public private(set) var redoStacks: [String: [StudySetUndoSnapshot]] = [:]
    public var maxHistoryDepth: Int = 60

    private weak var activeStoreHint: MarginWorkspaceStore?
    private var activeOwnerHintID: String?
    private var isRestoringSnapshot: Bool = false

    private enum RestoreError: LocalizedError {
        case ownerUnavailable
        case scopeMismatch
        case movedRecord
        case settingConflict
        case settingPersistenceFailed

        var errorDescription: String? {
            switch self {
            case .ownerUnavailable:
                return "文档或学习集已删除或位于回收站"
            case .scopeMismatch:
                return "撤销记录与当前工作区不匹配"
            case .movedRecord:
                return "记录已移至另一文档或学习集，无法覆盖"
            case .settingConflict:
                return "目录已由其他操作修改，无法覆盖较新的目录"
            case .settingPersistenceFailed:
                return "目录撤销状态未能保存"
            }
        }
    }

    public init() {}

    func recordPDFExtendedNote(_ step: PDFExtendedNoteUndoStep, in store: MarginWorkspaceStore, actionName: String) {
        activeStoreHint = store
        let snapshot = StudySetUndoSnapshot(studySetID: step.studySetID, actionName: actionName, studySet: nil,
                                            nodes: [], excerpts: [], frames: [], crossLinks: [], focusedNodeID: nil,
                                            selectedNodeIDs: [], activeChildMindMapOwnerID: nil,
                                            documentID: step.studySetID.isEmpty ? step.documentID : nil, pdfExtendedNoteChange: step)
        pushSnapshot(snapshot)
    }

    func recordPDFExcerptDeletion(_ change: PDFExcerptDeletionHistory, for excerpt: Excerpt, in store: MarginWorkspaceStore) {
        activeStoreHint = store
        var snapshot = StudySetUndoSnapshot(studySetID: excerpt.studySetID, actionName: "删除摘录", studySet: nil, nodes: [],
                                            excerpts: [], frames: [], crossLinks: [], focusedNodeID: nil, selectedNodeIDs: [],
                                            activeChildMindMapOwnerID: nil, documentID: excerpt.studySetID.isEmpty ? excerpt.documentID : nil)
        snapshot.pdfExcerptDeletion = change
        pushSnapshot(snapshot)
    }

    private func applyPDFExtendedNoteEntry(_ entry: StudySetUndoSnapshot, into store: MarginWorkspaceStore, undoing: Bool) -> Bool {
        let owner = entry.ownerKey
        var source = (undoing ? undoStacks[owner] : redoStacks[owner]) ?? []
        var opposite = entry
        do {
            let paperID: String
            let previousRevision: Int
            let revision: Int
            if let step = entry.pdfExtendedNoteChange {
                let inverse = try store.performMutation { try store.database.inTransaction {
                    try entry.verifyGeneration(store.database)
                    return try store.database.applyPDFExtendedNoteUndo(step)
                } }
                opposite.pdfExtendedNoteChange = inverse
                (paperID, previousRevision, revision) = (step.id, step.previousRevision, inverse.expectedRevision)
            } else if let deletion = entry.pdfExcerptDeletion {
                let inverse = try store.performMutation { try store.database.inTransaction {
                    try entry.verifyGeneration(store.database)
                    return try store.database.applyPDFExcerptDeletionUndo(deletion)
                } }
                opposite.pdfExcerptDeletion = inverse
                (paperID, previousRevision, revision) = (deletion.paperID, deletion.previousRevision, inverse.expectedRevision)
            } else { return false }
            source.removeLast()
            PDFExcerptDeletionHistory.rebase(in: &source, paperID: paperID, from: previousRevision, to: revision,
                                             note: \.pdfExtendedNoteChange, deletion: \.pdfExcerptDeletion)
            entry.pdfExcerptDeletion?.rebaseOtherPapers(in: &source, note: \.pdfExtendedNoteChange, deletion: \.pdfExcerptDeletion)
            if undoing {
                undoStacks[owner] = source
                redoStacks[owner] = bounded((redoStacks[owner] ?? []) + [opposite])
            } else {
                redoStacks[owner] = source
                undoStacks[owner] = bounded((undoStacks[owner] ?? []) + [opposite])
            }
            if entry.pdfExcerptDeletion != nil || entry.pdfExtendedNoteChange?.capture != nil {
                if let study = store.activeStudySet, !entry.studySetID.isEmpty { store.reloadActiveStudySetContents(for: study) }
                else { store.reloadActiveDocumentContents() }
            } else if let step = entry.pdfExtendedNoteChange {
                var restored = step.previous
                restored?.revision = revision
                store.updatePDFExtendedNote(id: paperID, value: restored)
            }
            store.showToast("\(undoing ? "已撤销" : "已重做")：\(entry.actionName)")
            return true
        } catch {
            store.showToast(error.localizedDescription)
            return false
        }
    }

    /// Called after the TOC write succeeds. Offline database edits do not invent GUI history.
    /// Both raw values retain nil as an absent setting, distinct from an empty outline.
    public func recordDocumentTOCChange(
        in store: MarginWorkspaceStore,
        documentID: String,
        beforeValue: String?,
        afterValue: String?,
        actionName: String = "编辑目录"
    ) throws {
        guard !isRestoringSnapshot, let owner = activeOwnerKey(in: store) else {
            throw RestoreError.scopeMismatch
        }
        try validateDocumentTOCOwner(documentID, in: store)
        let key = MarginDocumentTOCResolver.virtualTOCKey(for: documentID)
        guard store.database.getSetting(forKey: key) == afterValue else {
            throw RestoreError.settingConflict
        }
        guard beforeValue != afterValue else { return }
        activeStoreHint = store
        activeOwnerHintID = owner
        let standalone: Bool
        if case .documentReader = store.activeRoute { standalone = true } else { standalone = false }
        let entry = StudySetUndoSnapshot(
            studySetID: standalone ? "" : (store.activeStudySet?.id ?? ""),
            actionName: actionName, studySet: nil, nodes: [], excerpts: [], frames: [], crossLinks: [],
            focusedNodeID: nil, selectedNodeIDs: [], activeChildMindMapOwnerID: nil,
            documentID: standalone ? documentID : nil,
            documentTOCChange: DocumentTOCUndoChange(
                documentID: documentID, beforeValue: beforeValue, afterValue: afterValue
            )
        )
        pushSnapshot(entry)
    }

    private func validateDocumentTOCOwner(_ documentID: String, in store: MarginWorkspaceStore) throws {
        guard let document = store.database.getDocument(id: documentID), !document.isTrashed else {
            throw RestoreError.ownerUnavailable
        }
        switch store.activeRoute {
        case .documentReader(let id):
            guard id == documentID, store.activeDocument?.id == id else { throw RestoreError.scopeMismatch }
        case .studySet(let id):
            guard store.activeStudySet?.id == id,
                  let study = store.database.getStudySet(id: id), !study.isTrashed,
                  study.documentIDs.contains(documentID) else { throw RestoreError.scopeMismatch }
        case .library, .reviewDeck:
            throw RestoreError.scopeMismatch
        }
    }

    /// Typed commands share ordering and capacity with ordinary card/map snapshots.
    private func applyDocumentTOCEntry(
        _ entry: StudySetUndoSnapshot, into store: MarginWorkspaceStore, undoing: Bool
    ) -> Bool {
        guard let change = entry.documentTOCChange,
              entry.ownerKey == activeOwnerKey(in: store), !isRestoringSnapshot else { return false }
        isRestoringSnapshot = true
        defer { isRestoringSnapshot = false }
        let owner = entry.ownerKey
        let expected = undoing ? change.afterValue : change.beforeValue
        let target = undoing ? change.beforeValue : change.afterValue
        let key = MarginDocumentTOCResolver.virtualTOCKey(for: change.documentID)
        var source = (undoing ? undoStacks[owner] : redoStacks[owner]) ?? []
        guard source.last?.id == entry.id else { return false }
        do {
            try store.performMutation {
                try store.database.inTransaction {
                    try entry.verifyGeneration(store.database)
                    try validateDocumentTOCOwner(change.documentID, in: store)
                    guard store.database.getSetting(forKey: key) == expected else {
                        throw RestoreError.settingConflict
                    }
                    if let target {
                        store.database.setSetting(target, forKey: key)
                    } else {
                        try store.database.removeSetting(forKey: key)
                    }
                    guard store.database.getSetting(forKey: key) == target else {
                        throw RestoreError.settingPersistenceFailed
                    }
                }
            }
            source.removeLast()
            if undoing {
                undoStacks[owner] = source
                redoStacks[owner] = bounded((redoStacks[owner] ?? []) + [entry])
            } else {
                redoStacks[owner] = source
                undoStacks[owner] = bounded((undoStacks[owner] ?? []) + [entry])
            }
            switch store.activeRoute {
            case .documentReader: store.reloadActiveDocumentContents()
            case .studySet:
                if let study = store.activeStudySet { store.reloadActiveStudySetContents(for: study) }
            case .library, .reviewDeck: break
            }
            store.showToast("\(undoing ? "已撤销" : "已重做")：\(entry.actionName)")
            return true
        } catch {
            // CAS conflicts and SQLite failures leave both history stacks and DB state intact.
            store.showToast("\(undoing ? "撤销失败" : "重做失败")：\(error.localizedDescription)")
            return false
        }
    }

    public nonisolated static func documentOwnerKey(_ documentID: String) -> String {
        "document:\(documentID)"
    }

    /// Review owns its own scheduler undo; library navigation never exposes editor history.
    public func activeOwnerKey(in store: MarginWorkspaceStore) -> String? {
        switch store.activeRoute {
        case .documentReader(let documentID):
            guard let document = store.activeDocument,
                  document.id == documentID, !document.isTrashed else { return nil }
            return Self.documentOwnerKey(documentID)
        case .studySet(let studySetID):
            guard let studySet = store.activeStudySet,
                  studySet.id == studySetID, !studySet.isTrashed else { return nil }
            return studySetID
        case .library, .reviewDeck:
            return nil
        }
    }

    public var canUndo: Bool {
        if let store = activeStoreHint { return canUndo(in: store) }
        guard let owner = activeOwnerHintID else { return false }
        return !(undoStacks[owner]?.isEmpty ?? true)
    }

    public var canRedo: Bool {
        if let store = activeStoreHint { return canRedo(in: store) }
        guard let owner = activeOwnerHintID else { return false }
        return !(redoStacks[owner]?.isEmpty ?? true)
    }

    public func canUndo(in store: MarginWorkspaceStore) -> Bool {
        guard let owner = activeOwnerKey(in: store), let entry = undoStacks[owner]?.last else { return false }
        return (try? entry.verifyGeneration(store.database)) != nil
    }

    public func canRedo(in store: MarginWorkspaceStore) -> Bool {
        guard let owner = activeOwnerKey(in: store), let entry = redoStacks[owner]?.last else { return false }
        return (try? entry.verifyGeneration(store.database)) != nil
    }

    public func canUndo(studySetID: String) -> Bool {
        !(undoStacks[studySetID]?.isEmpty ?? true)
    }

    public func canRedo(studySetID: String) -> Bool {
        !(redoStacks[studySetID]?.isEmpty ?? true)
    }

    public func latestUndoActionName(in store: MarginWorkspaceStore) -> String? {
        guard let owner = activeOwnerKey(in: store) else { return nil }
        return undoStacks[owner]?.last?.actionName
    }

    public func latestRedoActionName(in store: MarginWorkspaceStore) -> String? {
        guard let owner = activeOwnerKey(in: store) else { return nil }
        return redoStacks[owner]?.last?.actionName
    }

    public func makeSnapshot(
        from store: MarginWorkspaceStore,
        actionName: String = "脑图编辑"
    ) -> StudySetUndoSnapshot? {
        activeStoreHint = store
        guard let owner = activeOwnerKey(in: store) else {
            activeOwnerHintID = nil
            return nil
        }
        activeOwnerHintID = owner

        switch store.activeRoute {
        case .documentReader(let documentID):
            return StudySetUndoSnapshot(
                studySetID: "",
                actionName: actionName,
                studySet: nil,
                nodes: [],
                excerpts: store.excerpts.filter { $0.studySetID.isEmpty && $0.documentID == documentID },
                frames: [],
                crossLinks: [],
                focusedNodeID: nil,
                selectedNodeIDs: [],
                activeChildMindMapOwnerID: nil,
                documentID: documentID,
                annotations: store.annotations.filter { $0.studySetID.isEmpty && $0.documentID == documentID },
                documentInkLayers: store.readerInkLayers(for: documentID)
            ).tagged(store.database)
        case .studySet:
            guard let studySet = store.activeStudySet else { return nil }
            return StudySetUndoSnapshot(
                studySetID: studySet.id,
                actionName: actionName,
                studySet: studySet,
                nodes: store.nodes,
                excerpts: store.excerpts,
                frames: store.frames,
                crossLinks: store.crossLinks,
                flashcards: store.studySetFlashcards,
                focusedNodeID: store.focusedNodeID,
                selectedNodeIDs: store.selectedNodeIDs,
                activeChildMindMapOwnerID: store.activeChildMindMapOwnerID,
                focusedBranchNodeID: store.focusedBranchNodeID,
                annotations: store.annotations
            ).tagged(store.database)
        case .library, .reviewDeck:
            return nil
        }
    }

    /// Captures the current route's records before a mutation, without reading the database.
    public func recordSnapshot(
        in store: MarginWorkspaceStore,
        actionName: String = "脑图编辑"
    ) {
        guard !isRestoringSnapshot,
              let snapshot = makeSnapshot(from: store, actionName: actionName) else { return }
        pushSnapshot(snapshot)
    }

    public func captureBeforeMutation(
        in store: MarginWorkspaceStore,
        actionName: String = "脑图编辑"
    ) {
        recordSnapshot(in: store, actionName: actionName)
    }

    private func bounded(_ stack: [StudySetUndoSnapshot]) -> [StudySetUndoSnapshot] {
        Array(stack.suffix(max(1, maxHistoryDepth)))
    }

    func pushSnapshot(_ snapshot: StudySetUndoSnapshot, virtualRows: VirtualExcerptRowChange?) {
        guard let virtualRows else { pushSnapshot(snapshot); return }
        var entry = StudySetUndoSnapshot(studySetID: snapshot.studySetID, actionName: snapshot.actionName, studySet: nil,
                                         nodes: [], excerpts: [], frames: [], crossLinks: [], focusedNodeID: nil,
                                         selectedNodeIDs: [], activeChildMindMapOwnerID: nil, documentID: snapshot.documentID)
        entry.virtualRows = virtualRows
        pushSnapshot(entry)
    }

    private func applyVirtualRowsEntry(_ entry: StudySetUndoSnapshot, in store: MarginWorkspaceStore, undoing: Bool) -> Bool {
        guard let change = entry.virtualRows else { return false }
        let owner = entry.ownerKey
        do {
            var inverse = entry
            inverse.virtualRows = try store.performMutation { try store.database.inTransaction {
                try entry.verifyGeneration(store.database)
                return try change.apply(in: store.database, studySetID: entry.studySetID, documentID: entry.documentID)
            } }
            if undoing {
                undoStacks[owner]?.removeLast()
                redoStacks[owner] = bounded((redoStacks[owner] ?? []) + [inverse])
            } else {
                redoStacks[owner]?.removeLast()
                undoStacks[owner] = bounded((undoStacks[owner] ?? []) + [inverse])
            }
            if let study = store.activeStudySet, !entry.studySetID.isEmpty { store.reloadActiveStudySetContents(for: study) }
            else { store.reloadActiveDocumentContents() }
            store.showToast("\(undoing ? "已撤销" : "已重做")：\(entry.actionName)")
            return true
        } catch {
            store.showToast(error.localizedDescription)
            return false
        }
    }

    public func pushSnapshot(_ input: StudySetUndoSnapshot) {
        guard !isRestoringSnapshot, !input.ownerKey.isEmpty else { return }
        var snapshot = input
        if let db = activeStoreHint?.database {
            if snapshot.restoreGeneration == nil { snapshot = input.tagged(db) }
            guard (try? snapshot.verifyGeneration(db)) != nil else { return }
            if let last = undoStacks[snapshot.ownerKey]?.last, (try? last.verifyGeneration(db)) == nil {
                clearHistory(ownerKey: snapshot.ownerKey)
            }
        }
        let owner = snapshot.ownerKey
        activeOwnerHintID = owner
        var stack = undoStacks[owner] ?? []
        redoStacks[owner] = []

        // An annotation-only edit is structural too. Navigation/focus alone is not.
        if let last = stack.last,
           last.documentID == snapshot.documentID,
           last.studySet == snapshot.studySet,
           last.nodes == snapshot.nodes,
           last.excerpts == snapshot.excerpts,
           last.annotations == snapshot.annotations,
           last.documentInkLayers == snapshot.documentInkLayers,
           last.frames == snapshot.frames,
           last.crossLinks == snapshot.crossLinks,
           last.documentTOCChange == snapshot.documentTOCChange,
           last.pdfExtendedNoteChange == snapshot.pdfExtendedNoteChange,
           last.pdfExcerptDeletion == snapshot.pdfExcerptDeletion,
           last.virtualRows == snapshot.virtualRows,
           last.flashcards == snapshot.flashcards {
            return
        }

        stack.append(snapshot)
        undoStacks[owner] = bounded(stack)
    }

    public func clearHistory(forStudySetID studySetID: String? = nil) {
        if let studySetID {
            clearHistory(ownerKey: studySetID)
        } else {
            undoStacks.removeAll()
            redoStacks.removeAll()
            activeOwnerHintID = nil
        }
    }

    public func clearHistory(forDocumentID documentID: String) {
        clearHistory(ownerKey: Self.documentOwnerKey(documentID))
    }

    private func clearHistory(ownerKey: String) {
        undoStacks.removeValue(forKey: ownerKey)
        redoStacks.removeValue(forKey: ownerKey)
        if activeOwnerHintID == ownerKey { activeOwnerHintID = nil }
    }

    @discardableResult
    public func undo(in store: MarginWorkspaceStore) -> Bool {
        guard !isRestoringSnapshot,
              let owner = activeOwnerKey(in: store),
              let target = undoStacks[owner]?.last else { return false }
        guard (try? target.verifyGeneration(store.database)) != nil else {
            clearHistory(ownerKey: owner)
            return false
        }
        if target.pdfExtendedNoteChange != nil || target.pdfExcerptDeletion != nil { return applyPDFExtendedNoteEntry(target, into: store, undoing: true) }
        if target.virtualRows != nil { return applyVirtualRowsEntry(target, in: store, undoing: true) }
        if target.documentTOCChange != nil {
            return applyDocumentTOCEntry(target, into: store, undoing: true)
        }
        guard let current = makeSnapshot(from: store, actionName: target.actionName) else { return false }

        do {
            try applySnapshot(target, into: store)
            var source = undoStacks[owner] ?? []
            source.removeLast()
            undoStacks[owner] = source
            redoStacks[owner] = bounded((redoStacks[owner] ?? []) + [current])
            store.showToast("已撤销：\(target.actionName)")
            return true
        } catch {
            // Keep both stacks intact if the transaction or owner validation fails.
            store.showToast("撤销失败：\(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    public func redo(in store: MarginWorkspaceStore) -> Bool {
        guard !isRestoringSnapshot,
              let owner = activeOwnerKey(in: store),
              let target = redoStacks[owner]?.last else { return false }
        guard (try? target.verifyGeneration(store.database)) != nil else {
            clearHistory(ownerKey: owner)
            return false
        }
        if target.pdfExtendedNoteChange != nil || target.pdfExcerptDeletion != nil { return applyPDFExtendedNoteEntry(target, into: store, undoing: false) }
        if target.virtualRows != nil { return applyVirtualRowsEntry(target, in: store, undoing: false) }
        if target.documentTOCChange != nil {
            return applyDocumentTOCEntry(target, into: store, undoing: false)
        }
        guard let current = makeSnapshot(from: store, actionName: target.actionName) else { return false }

        do {
            try applySnapshot(target, into: store)
            var source = redoStacks[owner] ?? []
            source.removeLast()
            redoStacks[owner] = source
            undoStacks[owner] = bounded((undoStacks[owner] ?? []) + [current])
            store.showToast("已重做：\(target.actionName)")
            return true
        } catch {
            store.showToast("重做失败：\(error.localizedDescription)")
            return false
        }
    }

    private func applySnapshot(_ snapshot: StudySetUndoSnapshot, into store: MarginWorkspaceStore) throws {
        guard snapshot.documentTOCChange == nil,
              snapshot.ownerKey == activeOwnerKey(in: store) else { throw RestoreError.scopeMismatch }
        isRestoringSnapshot = true
        defer { isRestoringSnapshot = false }

        if let documentID = snapshot.documentID {
            try restoreDocumentSnapshot(snapshot, documentID: documentID, into: store)
        } else {
            try restoreStudySnapshot(snapshot, into: store)
        }
    }

    private func restoreDocumentSnapshot(
        _ snapshot: StudySetUndoSnapshot,
        documentID: String,
        into store: MarginWorkspaceStore
    ) throws {
        guard snapshot.studySetID.isEmpty, snapshot.studySet == nil,
              snapshot.nodes.isEmpty, snapshot.frames.isEmpty, snapshot.crossLinks.isEmpty,
              snapshot.flashcards?.isEmpty != false,
              snapshot.excerpts.allSatisfy({ $0.studySetID.isEmpty && $0.documentID == documentID }),
              snapshot.annotations?.allSatisfy({ $0.studySetID.isEmpty && $0.documentID == documentID }) != false else {
            throw RestoreError.scopeMismatch
        }
        let db = store.database
        try db.inTransaction {
            try snapshot.verifyGeneration(db)
            guard var document = db.getDocument(id: documentID), !document.isTrashed else {
                throw RestoreError.ownerUnavailable
            }
            // A record transferred elsewhere after capture must never be overwritten.
            for excerpt in snapshot.excerpts {
                if let existing = db.getExcerpt(id: excerpt.id),
                   !existing.studySetID.isEmpty || existing.documentID != documentID {
                    throw RestoreError.movedRecord
                }
            }
            for annotation in snapshot.annotations ?? [] {
                if let existing = db.getAnnotation(id: annotation.id),
                   !existing.studySetID.isEmpty || existing.documentID != documentID {
                    throw RestoreError.movedRecord
                }
            }
            let existingExcerpts = db.listDocumentExcerpts(documentID: documentID)
            try db.verifyLegacyVirtualExcerptRestore(snapshot.excerpts, replacing: existingExcerpts)
            let targetExcerptIDs = Set(snapshot.excerpts.map(\.id))
            for existing in existingExcerpts
                where !targetExcerptIDs.contains(existing.id) {
                try db.deleteExcerpt(id: existing.id)
            }
            for excerpt in snapshot.excerpts {
                try db.upsertExcerpt(excerpt)
            }
            if let annotations = snapshot.annotations {
                let targetAnnotationIDs = Set(annotations.map(\.id))
                for existing in db.listDocumentAnnotations(documentID: documentID)
                    where !targetAnnotationIDs.contains(existing.id) {
                    try db.deleteAnnotation(id: existing.id)
                }
                for annotation in annotations {
                    try db.upsertAnnotation(annotation)
                }
            }
            if let layers = snapshot.documentInkLayers {
                let restored = layers.preservingDisplay(from: document.inkLayers ?? .init())
                let next: ReaderInkLayerState? = restored == .init() ? nil : restored
                if document.inkLayers != next {
                    document.inkLayers = next
                    try db.upsertDocument(document)
                }
            }
        }
        store.reloadActiveDocumentContents()
    }

    private func restoreStudySnapshot(
        _ snapshot: StudySetUndoSnapshot,
        into store: MarginWorkspaceStore
    ) throws {
        let db = store.database
        let studySetID = snapshot.studySetID
        guard !studySetID.isEmpty,
              snapshot.studySet?.id == nil || snapshot.studySet?.id == studySetID,
              snapshot.nodes.allSatisfy({ $0.studySetID == studySetID }),
              snapshot.excerpts.allSatisfy({ $0.studySetID == studySetID }),
              snapshot.frames.allSatisfy({ $0.studySetID == studySetID }),
              snapshot.crossLinks.allSatisfy({ $0.studySetID == studySetID }),
              snapshot.annotations?.allSatisfy({ $0.studySetID == studySetID }) != false,
              snapshot.flashcards?.allSatisfy({ $0.studySetID == studySetID }) != false else {
            throw RestoreError.scopeMismatch
        }

        try db.inTransaction {
            try snapshot.verifyGeneration(db)
            guard let currentStudySet = db.getStudySet(id: studySetID), !currentStudySet.isTrashed else {
                throw RestoreError.ownerUnavailable
            }
            try db.verifyLegacyVirtualExcerptRestore(snapshot.excerpts, replacing: db.listExcerpts(studySetID: studySetID))
            var referencedDocumentIDs = Set(snapshot.studySet?.documentIDs ?? [])
            referencedDocumentIDs.formUnion(snapshot.excerpts.map(\.documentID))
            referencedDocumentIDs.formUnion((snapshot.annotations ?? []).map(\.documentID))
            referencedDocumentIDs.formUnion(snapshot.nodes.compactMap(\.documentID))
            referencedDocumentIDs.formUnion((snapshot.flashcards ?? []).compactMap(\.documentID))
            for documentID in referencedDocumentIDs {
                guard let document = db.getDocument(id: documentID), !document.isTrashed else {
                    throw RestoreError.ownerUnavailable
                }
            }

            // All tables use global record IDs; never reclaim a record transferred
            // to another workspace after this snapshot was captured.
            for node in snapshot.nodes {
                if let current = db.getNode(id: node.id), current.studySetID != studySetID {
                    throw RestoreError.movedRecord
                }
            }
            for excerpt in snapshot.excerpts {
                if let current = db.getExcerpt(id: excerpt.id), current.studySetID != studySetID {
                    throw RestoreError.movedRecord
                }
            }
            for annotation in snapshot.annotations ?? [] {
                if let current = db.getAnnotation(id: annotation.id), current.studySetID != studySetID {
                    throw RestoreError.movedRecord
                }
            }
            for frame in snapshot.frames {
                if let current = db.getFrame(id: frame.id), current.studySetID != studySetID {
                    throw RestoreError.movedRecord
                }
            }
            for link in snapshot.crossLinks {
                if let current = db.getCrossLink(id: link.id), current.studySetID != studySetID {
                    throw RestoreError.movedRecord
                }
            }
            for card in snapshot.flashcards ?? [] {
                if let current = db.getFlashcard(id: card.id), current.studySetID != studySetID {
                    throw RestoreError.movedRecord
                }
            }

            if var studySet = snapshot.studySet {
                guard !studySet.isTrashed else { throw RestoreError.ownerUnavailable }
                let storedLayers = studySet.inkLayersByDocument ?? [:]
                let liveLayers = currentStudySet.inkLayersByDocument ?? [:]
                let restored = Set(storedLayers.keys).union(liveLayers.keys).reduce(into: [String: ReaderInkLayerState]()) { result, id in
                    let layers = (storedLayers[id] ?? .init()).preservingDisplay(from: liveLayers[id] ?? .init())
                    if layers != .init() { result[id] = layers }
                }
                studySet.inkLayersByDocument = restored.isEmpty ? nil : restored
                let priorNotebookIDs = Set((studySet.attachedNotebooks ?? []).map(\.notebookDocumentID))
                studySet.documentIDs.removeAll {
                    priorNotebookIDs.contains($0) && !currentStudySet.documentIDs.contains($0)
                }
                studySet.attachedNotebooks = currentStudySet.attachedNotebooks
                for pair in currentStudySet.attachedNotebooks ?? [] {
                    for id in [pair.sourceDocumentID, pair.notebookDocumentID] where !studySet.documentIDs.contains(id) {
                        studySet.documentIDs.append(id)
                    }
                }
                if let activeID = studySet.activeDocumentID, !studySet.documentIDs.contains(activeID) {
                    studySet.activeDocumentID = currentStudySet.activeDocumentID
                }
                try db.upsertStudySet(studySet)
            }
            let targetLinkIDs = Set(snapshot.crossLinks.map(\.id))
            let targetFrameIDs = Set(snapshot.frames.map(\.id))
            let targetNodeIDs = Set(snapshot.nodes.map(\.id))
            let targetExcerptIDs = Set(snapshot.excerpts.map(\.id))

            for link in db.listCrossLinks(studySetID: studySetID) where !targetLinkIDs.contains(link.id) {
                try db.deleteCrossLink(id: link.id)
            }
            for frame in db.listFrames(studySetID: studySetID) where !targetFrameIDs.contains(frame.id) {
                try db.deleteFrame(id: frame.id)
            }
            for node in db.listNodes(studySetID: studySetID) where !targetNodeIDs.contains(node.id) {
                try db.deleteNode(id: node.id)
            }
            for excerpt in db.listExcerpts(studySetID: studySetID) where !targetExcerptIDs.contains(excerpt.id) {
                try db.deleteExcerpt(id: excerpt.id)
            }
            for excerpt in snapshot.excerpts { try db.upsertExcerpt(excerpt) }
            for node in snapshot.nodes { try db.upsertNode(node) }
            for frame in snapshot.frames { try db.upsertFrame(frame) }
            for link in snapshot.crossLinks { try db.upsertCrossLink(link) }

            if let annotations = snapshot.annotations {
                let targetAnnotationIDs = Set(annotations.map(\.id))
                for annotation in db.listAnnotations(studySetID: studySetID)
                    where !targetAnnotationIDs.contains(annotation.id) {
                    try db.deleteAnnotation(id: annotation.id)
                }
                for annotation in annotations { try db.upsertAnnotation(annotation) }
            }
            if let cards = snapshot.flashcards {
                let targetCardIDs = Set(cards.map(\.id))
                for card in db.listFlashcards(studySetID: studySetID) where !targetCardIDs.contains(card.id) {
                    // Completed review work belongs to the independent review deck.
                    // Node/excerpt deletion above already detaches removed sources.
                    guard card.reps == 0, card.lastReviewedAt == nil else { continue }
                    try db.deleteFlashcard(id: card.id)
                }
                for var card in cards {
                    if let current = db.getFlashcard(id: card.id) {
                        // Restore study content while preserving current scheduling.
                        card.stability = current.stability
                        card.difficulty = current.difficulty
                        card.elapsedDays = current.elapsedDays
                        card.scheduledDays = current.scheduledDays
                        card.reps = current.reps
                        card.lapses = current.lapses
                        card.state = current.state
                        card.sm2EaseFactor = current.sm2EaseFactor
                        card.sm2Interval = current.sm2Interval
                        card.dueAt = current.dueAt
                        card.lastReviewedAt = current.lastReviewedAt
                    }
                    try db.upsertFlashcard(card)
                }
            }
        }

        store.allFlashcards = db.listFlashcards()
        if let refreshedStudySet = db.getStudySet(id: studySetID) {
            store.activeStudySet = refreshedStudySet
            if let index = store.studySets.firstIndex(where: { $0.id == studySetID }) {
                store.studySets[index] = refreshedStudySet
            }
            store.reloadActiveStudySetContents(for: refreshedStudySet)
        }

        let nodeByID = Dictionary(uniqueKeysWithValues: store.nodes.map { ($0.id, $0) })
        if let owner = snapshot.activeChildMindMapOwnerID,
           let node = nodeByID[owner], node.hasChildMindMap {
            store.activeChildMindMapOwnerID = owner
        } else {
            store.activeChildMindMapOwnerID = nil
        }
        if let branchID = snapshot.focusedBranchNodeID,
           let node = nodeByID[branchID],
           node.childMindMapOwnerID == store.activeChildMindMapOwnerID {
            store.focusedBranchNodeID = branchID
        } else {
            store.focusedBranchNodeID = nil
        }

        let visibleIDs = Set(store.visibleMindMapNodes.map(\.id))
        store.selectedNodeIDs = snapshot.selectedNodeIDs.intersection(visibleIDs)
        if let focused = snapshot.focusedNodeID, visibleIDs.contains(focused) {
            store.focusedNodeID = focused
        } else if let firstSelected = store.selectedNodeIDs.first {
            store.focusedNodeID = firstSelected
        } else {
            store.focusedNodeID = store.visibleMindMapNodes.first(where: { $0.parentID == nil })?.id
                ?? store.visibleMindMapNodes.first?.id
        }
        if let focused = store.focusedNodeID, store.selectedNodeIDs.isEmpty {
            store.selectedNodeIDs = [focused]
        }
        store.layoutRefreshTrigger = UUID()
    }
}

// MARK: - Reading History, Undo Helpers & Batch Operations on MarginWorkspaceStore

public extension MarginWorkspaceStore {
    private static let maxReadingHistoryDepth = 120

    // MARK: 1. Reading Location Back / Forward Stack (⌘[ / ⌘])

    private var acceptsReadingHistory: Bool {
        switch activeRoute {
        case .documentReader, .studySet: return true
        case .library, .reviewDeck: return false
        }
    }

    var canNavigateReadingBack: Bool {
        acceptsReadingHistory && !readingBackStack.isEmpty
    }

    var canNavigateReadingForward: Bool {
        acceptsReadingHistory && !readingForwardStack.isEmpty
    }

    func recordReadingJump(fromDocID: String, fromPage: Int) {
        guard acceptsReadingHistory, !fromDocID.isEmpty else { return }
        let location = readingHistoryEntry(documentID: fromDocID, pageIndex: max(0, fromPage))
        if readingBackStack.last == location {
            readingForwardStack.removeAll()
            return
        }
        readingBackStack.append(location)
        if readingBackStack.count > Self.maxReadingHistoryDepth {
            readingBackStack.removeFirst(readingBackStack.count - Self.maxReadingHistoryDepth)
        }
        readingForwardStack.removeAll()
    }

    /// Unavailable destinations are discarded; callers can distinguish a real jump from exhaustion.
    @discardableResult
    func navigateReadingBack() -> Bool {
        guard acceptsReadingHistory else { return false }
        let current = activeDocument.map { readingHistoryEntry(documentID: $0.id, pageIndex: max(0, activePageIndex)) }
        while let target = readingBackStack.popLast() {
            guard applyReadingHistoryDestination(documentID: target.documentID, pageIndex: target.pageIndex, viewportAnchor: target.viewportAnchor) else {
                continue
            }
            if let current, readingForwardStack.last != current {
                readingForwardStack.append(current)
                if readingForwardStack.count > Self.maxReadingHistoryDepth {
                    readingForwardStack.removeFirst(readingForwardStack.count - Self.maxReadingHistoryDepth)
                }
            }
            return true
        }
        return false
    }

    @discardableResult
    func navigateReadingForward() -> Bool {
        guard acceptsReadingHistory else { return false }
        let current = activeDocument.map { readingHistoryEntry(documentID: $0.id, pageIndex: max(0, activePageIndex)) }
        while let target = readingForwardStack.popLast() {
            guard applyReadingHistoryDestination(documentID: target.documentID, pageIndex: target.pageIndex, viewportAnchor: target.viewportAnchor) else {
                continue
            }
            if let current, readingBackStack.last != current {
                readingBackStack.append(current)
                if readingBackStack.count > Self.maxReadingHistoryDepth {
                    readingBackStack.removeFirst(readingBackStack.count - Self.maxReadingHistoryDepth)
                }
            }
            return true
        }
        return false
    }

    private func applyReadingHistoryDestination(documentID: String, pageIndex: Int, viewportAnchor: ReaderViewportAnchor?) -> Bool {
        guard let document = database.getDocument(id: documentID),
              !document.isTrashed, document.pageCount > 0 else { return false }
        switch activeRoute {
        case .documentReader:
            if openReaderDocuments.contains(where: { $0.id == documentID }) {
                selectReaderDocument(documentID)
            } else {
                openDocument(document)
            }
        case .studySet(let studySetID):
            guard activeStudySet?.id == studySetID,
                  let studySet = database.getStudySet(id: studySetID), !studySet.isTrashed,
                  studySet.documentIDs.contains(documentID) else { return false }
            if activeDocument?.id != documentID {
                selectMountedDocument(documentID)
            }
            guard activeDocument?.id == documentID else { return false }
            switch studySet.viewMode {
            case .mindMapOnly:
                updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
            case .outlineOnly:
                updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
            default:
                break
            }
            guard activeRoute == .studySet(studySetID: studySetID),
                  let mode = activeStudySet?.viewMode,
                  mode == .docOnly || mode == .splitDocAndMindMap || mode == .splitDocAndOutline else {
                return false
            }
        case .library, .reviewDeck:
            return false
        }

        guard activeDocument?.id == documentID else { return false }
        let clampedPage = max(0, min(document.pageCount - 1, pageIndex))
        updateDocumentProgress(documentID: documentID, pageIndex: clampedPage)
        guard activeDocument?.id == documentID, activePageIndex == clampedPage else { return false }
        if let viewportAnchor {
            readerZoomScale = viewportAnchor.zoom
            recordReaderViewport(documentID: documentID, pageIndex: clampedPage, anchor: viewportAnchor)
        }
        latestPulseJump = PulseJumpRequest(
            studySetID: isDocumentReaderVisible ? nil : activeStudySet?.id,
            documentID: documentID,
            pageIndex: clampedPage,
            viewportAnchor: viewportAnchor
        )
        return true
    }

    // MARK: 2. StudySet Snapshot Undo / Redo Convenience Wrappers

    var canUndoStudySet: Bool {
        MarginUndoManager.shared.canUndo(in: self)
    }

    var canRedoStudySet: Bool {
        MarginUndoManager.shared.canRedo(in: self)
    }

    func recordUndoSnapshot(_ actionName: String = "脑图编辑") {
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: actionName)
    }

    func undoStudySet() {
        MarginUndoManager.shared.undo(in: self)
    }

    func redoStudySet() {
        MarginUndoManager.shared.redo(in: self)
    }

    func updateNodeWithUndo(_ node: MindMapNode, actionName: String = "编辑卡片") {
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: actionName)
        updateNode(node)
    }

    func reparentNodeWithUndo(nodeID: String, newParentID: String?, insertIndex: Int? = nil) {
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "移动卡片层级")
        reparentNode(nodeID: nodeID, newParentID: newParentID, insertIndex: insertIndex)
    }

    func mergeNodesWithUndo(sourceIDs: [String], intoTargetID targetID: String) {
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "合并卡片")
        mergeNodes(sourceIDs: sourceIDs, intoTargetID: targetID)
    }

    func deleteNodesWithUndo(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "删除卡片")
        deleteNodes(ids: ids)
    }

    // MARK: 3. Batch Node & Trash Helpers

    func batchColorNodes(_ ids: Set<String>, colorIndex: Int) {
        guard let ss = activeStudySet, !ids.isEmpty else { return }
        let clampedColor = max(0, min(15, colorIndex))
        let targetNodes = nodes.filter { ids.contains($0.id) }
        guard !targetNodes.isEmpty else { return }

        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "批量修改卡片颜色")

        let now = Date()
        var affectedExcerptIDs = Set<String>()
        var didUpdateFlashcards = false
        try? database.inTransaction {
            for var node in targetNodes {
                node.colorIndex = clampedColor
                node.updatedAt = now
                try database.upsertNode(node)

                var linkedExcerptIDs: [String] = node.mergedExcerptIDs
                if let primaryExID = node.excerptID {
                    linkedExcerptIDs.append(primaryExID)
                }
                for exID in linkedExcerptIDs {
                    affectedExcerptIDs.insert(exID)
                    if var ex = database.getExcerpt(id: exID) {
                        ex.colorIndex = clampedColor
                        ex.updatedAt = now
                        try database.upsertExcerpt(ex)
                    }
                }
            }
            for var card in database.listFlashcards(studySetID: ss.id) {
                let matchedNode = card.sourceNodeID.map { ids.contains($0) } ?? false
                let matchedExcerpt = card.sourceExcerptID.map { affectedExcerptIDs.contains($0) } ?? false
                if (matchedNode || matchedExcerpt) && card.colorIndex != clampedColor {
                    card.colorIndex = clampedColor
                    try database.upsertFlashcard(card)
                    didUpdateFlashcards = true
                }
            }
        }

        excerpts = database.listExcerpts(studySetID: ss.id)
        nodes = database.listNodes(studySetID: ss.id)
        if didUpdateFlashcards {
            studySetFlashcards = database.listFlashcards(studySetID: ss.id)
            allFlashcards = database.listFlashcards()
        }
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
        showToast("已为 \(targetNodes.count) 张卡片应用「\(MarginTokens.swatch(clampedColor).name)」")
    }

    func batchTagNodes(_ ids: Set<String>, tag: String) {
        guard let ss = activeStudySet, !ids.isEmpty else { return }
        let normalizedTag = tag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .replacingOccurrences(of: " ", with: "_")
        guard !normalizedTag.isEmpty else { return }

        let targetNodes = nodes.filter { ids.contains($0.id) }
        guard !targetNodes.isEmpty else { return }

        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "批量添加标签 #\(normalizedTag)")

        let now = Date()
        var mutatedCount = 0
        try? database.inTransaction {
            for var node in targetNodes {
                if !node.tags.contains(normalizedTag) {
                    node.tags.append(normalizedTag)
                    node.tags.sort()
                    node.updatedAt = now
                    try database.upsertNode(node)
                    mutatedCount += 1
                }
                if let exID = node.excerptID, var ex = database.getExcerpt(id: exID), !ex.tags.contains(normalizedTag) {
                    ex.tags.append(normalizedTag)
                    ex.tags.sort()
                    ex.updatedAt = now
                    try database.upsertExcerpt(ex)
                }
            }
        }

        excerpts = database.listExcerpts(studySetID: ss.id)
        nodes = database.listNodes(studySetID: ss.id)
        layoutRefreshTrigger = UUID()
        showToast("已为 \(max(mutatedCount, targetNodes.count)) 张卡片添加 #\(normalizedTag)")
    }

    func emptyTrash() {
        let allDocs = database.listDocuments(includeTrashed: true)
        let allSets = database.listStudySets(includeTrashed: true)
        let trashedDocs = allDocs.filter(\.isTrashed)
        let trashedSets = allSets.filter(\.isTrashed)
        guard !trashedDocs.isEmpty || !trashedSets.isEmpty else {
            showToast("回收站已为空")
            return
        }

        let deletedDocIDs = Set(trashedDocs.map(\.id))
        let deletedSetIDs = Set(trashedSets.map(\.id))

        for doc in trashedDocs {
            try? database.deleteDocumentPermanently(id: doc.id)
            if database.getDocument(id: doc.id) == nil {
                MarginUndoManager.shared.clearHistory(forDocumentID: doc.id)
            }
        }

        // Note: deleteStudySetPermanently manages its own IMMEDIATE SQLite transaction internally
        for ss in trashedSets {
            MarginUndoManager.shared.clearHistory(forStudySetID: ss.id)
            try? database.deleteStudySetPermanently(id: ss.id)
            database.setSetting("", forKey: "mn4.studySet.coverPaletteIndex." + ss.id)
        }

        if !deletedDocIDs.isEmpty {
            let survivingSets = database.listStudySets(includeTrashed: true)
            try? database.inTransaction {
                for var ss in survivingSets where !deletedSetIDs.contains(ss.id) {
                    let filtered = ss.documentIDs.filter { !deletedDocIDs.contains($0) }
                    if filtered.count != ss.documentIDs.count {
                        ss.documentIDs = filtered
                        if let activeID = ss.activeDocumentID, deletedDocIDs.contains(activeID) {
                            ss.activeDocumentID = filtered.first
                        }
                        try database.upsertStudySet(ss)
                    }
                }
            }
        }

        readingBackStack.removeAll { deletedDocIDs.contains($0.documentID) }
        readingForwardStack.removeAll { deletedDocIDs.contains($0.documentID) }
        selectedDocumentIDs.subtract(deletedDocIDs)
        selectedStudySetIDs.subtract(deletedSetIDs)

        reloadAll()
        showToast("已清空回收站（清理 \(trashedDocs.count) 份文档、\(trashedSets.count) 个学习集）")
    }

    func restoreFromTrash(docIDs: Set<String> = [], studySetIDs: Set<String> = []) {
        guard !docIDs.isEmpty || !studySetIDs.isEmpty else { return }

        var restoredDocs = 0
        var restoredSets = 0

        try? database.inTransaction {
            for docID in docIDs {
                if var doc = database.getDocument(id: docID), doc.isTrashed {
                    doc.isTrashed = false
                    try database.upsertDocument(doc)
                    restoredDocs += 1
                }
            }
            for ssID in studySetIDs {
                if var ss = database.getStudySet(id: ssID), ss.isTrashed {
                    ss.isTrashed = false
                    try database.upsertStudySet(ss)
                    restoredSets += 1
                }
            }
        }

        selectedDocumentIDs.subtract(docIDs)
        selectedStudySetIDs.subtract(studySetIDs)
        reloadAll()

        let total = restoredDocs + restoredSets
        if total > 0 {
            showToast("已从回收站恢复 \(total) 个项目")
        }
    }
}
