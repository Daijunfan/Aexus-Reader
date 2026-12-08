import AppKit
import Combine
import Foundation
import MindMapCore
import MindMapUI

/// Lightweight `@MainActor` coordinator that bridges the active embedded `StudyMindMapSession`'s
/// `MindStore` undo/redo stack into `StudyTopToolbarView`'s unified history buttons (`#16.8`)
/// without creating retain cycles or leaking across Study sets.
@MainActor
final class StudyMindMapHistoryBridge: ObservableObject {
    static let shared = StudyMindMapHistoryBridge()

    private struct Entry {
        weak var editor: MindStore?
        var lastRevision: Int
        var lastMutationTime: CFTimeInterval
    }

    @Published private(set) var version: UInt64 = 0
    private var entries: [String: Entry] = [:]

    private init() {}

    func register(studyID: String, editor: MindStore) {
        let now = CACurrentMediaTime()
        if let existing = entries[studyID], existing.editor === editor {
            if existing.lastRevision != editor.revision {
                entries[studyID] = Entry(editor: editor, lastRevision: editor.revision, lastMutationTime: now)
                version &+= 1
            }
            return
        }
        entries[studyID] = Entry(editor: editor, lastRevision: editor.revision, lastMutationTime: 0)
        version &+= 1
    }

    func recordRevisionChange(studyID: String, editor: MindStore) {
        let now = CACurrentMediaTime()
        entries[studyID] = Entry(editor: editor, lastRevision: editor.revision, lastMutationTime: now)
        version &+= 1
    }

    func unregister(studyID: String, editor: MindStore) {
        if let existing = entries[studyID], existing.editor === editor || existing.editor == nil {
            entries.removeValue(forKey: studyID)
            version &+= 1
        }
    }

    func canUndo(for studyID: String?) -> Bool {
        guard let studyID, let editor = entries[studyID]?.editor else { return false }
        return editor.canUndo
    }

    func canRedo(for studyID: String?) -> Bool {
        guard let studyID, let editor = entries[studyID]?.editor else { return false }
        return editor.canRedo
    }

    func isMindMapFocused(for studyID: String?) -> Bool {
        guard let studyID, let editor = entries[studyID]?.editor,
              let window = WorkspaceInputCommit.hostWindow(store: editor) else { return false }
        return StudyMindMapWorkspace.ownsFocus(in: window)
    }

    func hasRecentMutation(for studyID: String?) -> Bool {
        guard let studyID, let entry = entries[studyID], entry.editor != nil else { return false }
        return entry.lastMutationTime > 0
    }

    @discardableResult
    func performUndo(for studyID: String?) -> Bool {
        guard let studyID, let editor = entries[studyID]?.editor, editor.canUndo else { return false }
        let window = WorkspaceInputCommit.hostWindow(store: editor)
        let changed = WorkspaceInputCommit.changeHistory(redo: false, in: window, store: editor)
        if !changed, editor.canUndo {
            editor.undo()
        }
        version &+= 1
        return true
    }

    @discardableResult
    func performRedo(for studyID: String?) -> Bool {
        guard let studyID, let editor = entries[studyID]?.editor, editor.canRedo else { return false }
        let window = WorkspaceInputCommit.hostWindow(store: editor)
        let changed = WorkspaceInputCommit.changeHistory(redo: true, in: window, store: editor)
        if !changed, editor.canRedo {
            editor.redo()
        }
        version &+= 1
        return true
    }
}
