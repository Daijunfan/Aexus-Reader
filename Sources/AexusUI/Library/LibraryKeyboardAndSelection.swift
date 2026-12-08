import SwiftUI
import AppKit
import AexusCore

/// The production mouse and keyboard paths share one ordered-range decision.
enum LibrarySelectionRange {
    struct Result: Equatable, Sendable {
        let selectedIDs: Set<String>
        let anchorID: String
    }

    nonisolated static func resolve(
        orderedIDs: [String],
        selectedIDs: Set<String>,
        anchorID: String?,
        targetID: String,
        modifier: LibrarySelectionModifier,
        fallbackAnchorID: String? = nil
    ) -> Result? {
        guard modifier == .extendRange || modifier == .extendRangeAdditively,
              let targetIndex = orderedIDs.firstIndex(of: targetID) else { return nil }
        let visibleSelection = selectedIDs.intersection(orderedIDs)
        let anchor = anchorID.flatMap { visibleSelection.contains($0) ? $0 : nil }
            ?? fallbackAnchorID.flatMap { visibleSelection.contains($0) ? $0 : nil }
            ?? orderedIDs.first(where: { visibleSelection.contains($0) })
            ?? targetID
        let anchorIndex = orderedIDs.firstIndex(of: anchor) ?? targetIndex
        let range = Set(orderedIDs[min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)])
        return Result(
            selectedIDs: modifier == .extendRangeAdditively ? visibleSelection.union(range) : range,
            anchorID: anchor
        )
    }
}

@MainActor
final class LibraryKeyboardWindowReference: ObservableObject {
    weak var window: NSWindow?
}

/// Associates the library shortcut monitor with this shelf's actual hosting window.
@MainActor
struct LibraryKeyboardWindowAnchor: NSViewRepresentable {
    let reference: LibraryKeyboardWindowReference

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.reference = reference
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.reference = reference
        reference.window = view.window
    }

    final class AnchorView: NSView {
        weak var reference: LibraryKeyboardWindowReference?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension MainLibraryShellView {
    // MARK: - Keyboard Navigation & Shortcuts Monitor

    func installLibraryKeyboardMonitor() {
        guard libraryKeyMonitor == nil else { return }
        libraryKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard store.isLibraryVisible, store.libraryUtilitySection == nil,
                  let ownerWindow = libraryKeyboardWindowReference.window,
                  event.window === ownerWindow,
                  ownerWindow.isKeyWindow,
                  ownerWindow.attachedSheet == nil,
                  NSApp.modalWindow == nil,
                  !isNewStudySetPresented,
                  !isBlankNotebookPresented,
                  newFolderParentTarget == nil,
                  renameTarget == nil,
                  tagTarget == nil,
                  attachDocsTargetStudySet == nil,
                  quickInfoTarget == nil,
                  moveToFolderTarget == nil,
                  !isFilterPopoverPresented,
                  !isSortPopoverPresented,
                  !isCreationPopoverPresented,
                  !isThemePopoverShown,
                  !isToolbarThemePopoverPresented,
                  !store.isOmniSearchPresented,
                  !store.isShortcutHUDPresented else {
                return event
            }

            if let editor = ownerWindow.firstResponder as? NSTextView,
               editor.hasMarkedText() {
                return event
            }

            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            if flags == [.command, .shift] && chars == "f" {
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = true
                return nil
            }
            if flags == [.command, .shift] && chars == "n" {
                newFolderParentTarget = NewFolderParentRequest(parentID: store.selectedFolderID)
                return nil
            }
            if flags == .command {
                switch chars {
                case "f":
                    store.isOmniSearchPresented = false
                    store.isShortcutHUDPresented = false
                    isInlineSearchFocused = true
                    return nil
                case "k":
                    store.isShortcutHUDPresented = false
                    store.isOmniSearchPresented.toggle()
                    return nil
                case "/":
                    store.isOmniSearchPresented = false
                    store.isShortcutHUDPresented.toggle()
                    return nil
                case "1":
                    clearLibrarySelection()
                    store.openLibrary(section: .documents)
                    store.showingTrash = false
                    store.selectedFolderID = nil
                    store.selectedTag = nil
                    smartCollection = .all
                    return nil
                case "2":
                    clearLibrarySelection()
                    store.openLibrary(section: .studySets)
                    store.showingTrash = false
                    store.selectedFolderID = nil
                    store.selectedTag = nil
                    smartCollection = .all
                    return nil
                case "3":
                    clearLibrarySelection()
                    store.openLibrary(section: .review)
                    store.showingTrash = false
                    store.selectedFolderID = nil
                    store.selectedTag = nil
                    smartCollection = .all
                    return nil
                default:
                    break
                }
            }

            if let tv = ownerWindow.firstResponder as? NSTextView,
               tv.isEditable,
               tv.window != nil,
               tv.superview != nil,
               !tv.isHiddenOrHasHiddenAncestor {
                if tv.hasMarkedText() { return event }
                if event.keyCode == 53 && flags.isEmpty && isInlineSearchFocused {
                    isInlineSearchFocused = false
                    ownerWindow.makeFirstResponder(nil)
                    return nil
                }
                return event
            }
            if let tf = ownerWindow.firstResponder as? NSTextField,
               tf.isEditable,
               tf.window != nil,
               tf.superview != nil,
               !tf.isHiddenOrHasHiddenAncestor {
                if event.keyCode == 53 && flags.isEmpty && isInlineSearchFocused {
                    isInlineSearchFocused = false
                    ownerWindow.makeFirstResponder(nil)
                    return nil
                }
                return event
            }

            if event.keyCode == 49 && flags.isEmpty {
                if openQuickInfoForCurrentSelection() {
                    return nil
                }
            }

            guard quickInfoTarget == nil else {
                return event
            }

            if flags == .command && chars == "i" {
                if openQuickInfoForCurrentSelection() {
                    return nil
                }
            }

            if flags == .command && chars == "d" && !store.showingTrash && store.workspaceMode == .studySets,
               let selectedStudySet = selectedVisibleStudySet() {
                if let duplicate = store.libraryDuplicateStudySet(id: selectedStudySet.id) {
                    store.selectedStudySetIDs = [duplicate.id]
                    anchorStudySetID = duplicate.id
                    libraryShelfFocus = .studySet(duplicate.id)
                }
                return nil
            }

            if flags == .command && chars == "a" {
                isBatchMode = true
                if store.showingTrash {
                    store.selectedDocumentIDs = Set(filteredDocuments.map(\.id))
                    store.selectedStudySetIDs = Set(filteredStudySets.map(\.id))
                } else if store.workspaceMode == .documents {
                    if !store.selectedStudySetIDs.isEmpty {
                        store.selectedStudySetIDs.removeAll()
                    }
                    anchorStudySetID = nil
                    store.selectedDocumentIDs = Set(filteredDocuments.map(\.id))
                } else if store.workspaceMode == .studySets || store.workspaceMode == .review {
                    if !store.selectedDocumentIDs.isEmpty {
                        store.selectedDocumentIDs.removeAll()
                    }
                    anchorDocumentID = nil
                    store.selectedStudySetIDs = Set(filteredStudySets.map(\.id))
                }
                return nil
            }

            if [123, 124, 125, 126].contains(event.keyCode) && (flags.isEmpty || flags == .shift) {
                let extend = flags.contains(.shift)
                if handleShelfArrowKey(keyCode: event.keyCode, extendRange: extend) {
                    return nil
                }
            }

            if event.keyCode == 53 && flags.isEmpty {
                if isBatchMode || activeSelectionCount > 0 {
                    clearLibrarySelection()
                    return nil
                }
                if !store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    store.librarySearchQuery = ""
                    return nil
                }
            }

            if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty && !store.showingTrash {
                if store.workspaceMode == .documents, let document = selectedVisibleDocument() {
                    clearLibrarySelection()
                    store.openDocument(document)
                    return nil
                } else if store.workspaceMode == .studySets, let studySet = selectedVisibleStudySet() {
                    clearLibrarySelection()
                    store.openStudySet(studySet)
                    return nil
                } else if store.workspaceMode == .review, let studySet = selectedVisibleStudySet() {
                    clearLibrarySelection()
                    store.openReviewDeck(deckID: studySet.id)
                    return nil
                }
            }

            if (event.keyCode == 51 || event.keyCode == 117) && (flags.isEmpty || flags == .command) && !store.showingTrash {
                if store.workspaceMode == .documents {
                    let ids = store.selectedDocumentIDs.intersection(filteredDocuments.map(\.id))
                    store.selectedDocumentIDs = ids
                    if !ids.isEmpty {
                        store.libraryMoveDocumentsToTrash(ids: ids, isTrashed: true)
                        anchorDocumentID = nil
                        libraryShelfFocus = nil
                        return nil
                    }
                } else if store.workspaceMode == .studySets {
                    let ids = store.selectedStudySetIDs.intersection(filteredStudySets.map(\.id))
                    store.selectedStudySetIDs = ids
                    if !ids.isEmpty {
                        store.libraryMoveStudySetsToTrash(ids: ids, isTrashed: true)
                        anchorStudySetID = nil
                        libraryShelfFocus = nil
                        return nil
                    }
                }
            }
            return event
        }
    }

    func removeLibraryKeyboardMonitor() {
        if let monitor = libraryKeyMonitor {
            NSEvent.removeMonitor(monitor)
            libraryKeyMonitor = nil
        }
    }

    func clearLibrarySelection() {
        // Navigation can change several scope values in one turn. Do not emit
        // repeated store-wide publications once the selection is already empty.
        if !store.selectedDocumentIDs.isEmpty {
            store.selectedDocumentIDs.removeAll()
        }
        if !store.selectedStudySetIDs.isEmpty {
            store.selectedStudySetIDs.removeAll()
        }
        if anchorDocumentID != nil { anchorDocumentID = nil }
        if anchorStudySetID != nil { anchorStudySetID = nil }
        if libraryShelfFocus != nil { libraryShelfFocus = nil }
        if isBatchMode { isBatchMode = false }
    }

    func handleDocSelection(_ id: String, modifier: LibrarySelectionModifier, orderedIDs: [String]) {
        let visibleIDs = Set(orderedIDs)
        guard visibleIDs.contains(id) else { return }
        var selected = store.selectedDocumentIDs.intersection(visibleIDs)

        switch modifier {
        case .replace:
            selected = [id]
            anchorDocumentID = id
        case .toggle:
            if selected.contains(id) {
                selected.remove(id)
            } else {
                selected.insert(id)
                anchorDocumentID = id
            }
        case .extendRange, .extendRangeAdditively:
            if let range = LibrarySelectionRange.resolve(
                orderedIDs: orderedIDs,
                selectedIDs: selected,
                anchorID: anchorDocumentID,
                targetID: id,
                modifier: modifier
            ) {
                selected = range.selectedIDs
                anchorDocumentID = range.anchorID
            }
        }

        store.selectedDocumentIDs = selected
        if let anchor = anchorDocumentID, !selected.contains(anchor) {
            anchorDocumentID = orderedIDs.first(where: { selected.contains($0) })
        }
        if selected.contains(id) {
            libraryShelfFocus = .document(id)
        } else if let remainingID = orderedIDs.first(where: { selected.contains($0) }) {
            libraryShelfFocus = .document(remainingID)
        } else {
            anchorDocumentID = nil
            libraryShelfFocus = nil
        }
    }

    func handleStudySetSelection(_ id: String, modifier: LibrarySelectionModifier, orderedIDs: [String]) {
        let visibleIDs = Set(orderedIDs)
        guard visibleIDs.contains(id) else { return }
        var selected = store.selectedStudySetIDs.intersection(visibleIDs)

        switch modifier {
        case .replace:
            selected = [id]
            anchorStudySetID = id
        case .toggle:
            if selected.contains(id) {
                selected.remove(id)
            } else {
                selected.insert(id)
                anchorStudySetID = id
            }
        case .extendRange, .extendRangeAdditively:
            if let range = LibrarySelectionRange.resolve(
                orderedIDs: orderedIDs,
                selectedIDs: selected,
                anchorID: anchorStudySetID,
                targetID: id,
                modifier: modifier
            ) {
                selected = range.selectedIDs
                anchorStudySetID = range.anchorID
            }
        }

        store.selectedStudySetIDs = selected
        if let anchor = anchorStudySetID, !selected.contains(anchor) {
            anchorStudySetID = orderedIDs.first(where: { selected.contains($0) })
        }
        if selected.contains(id) {
            libraryShelfFocus = .studySet(id)
        } else if let remainingID = orderedIDs.first(where: { selected.contains($0) }) {
            libraryShelfFocus = .studySet(remainingID)
        } else {
            anchorStudySetID = nil
            libraryShelfFocus = nil
        }
    }

    func selectedVisibleDocument() -> AexusDocument? {
        let documents = filteredDocuments
        if case .document(let id)? = libraryShelfFocus,
           store.selectedDocumentIDs.contains(id),
           let document = documents.first(where: { $0.id == id }) {
            return document
        }
        return documents.first(where: { store.selectedDocumentIDs.contains($0.id) })
    }

    func selectedVisibleStudySet() -> StudySet? {
        let studySets = filteredStudySets
        if case .studySet(let id)? = libraryShelfFocus,
           store.selectedStudySetIDs.contains(id),
           let studySet = studySets.first(where: { $0.id == id }) {
            return studySet
        }
        return studySets.first(where: { store.selectedStudySetIDs.contains($0.id) })
    }

    func openQuickInfoForCurrentSelection() -> Bool {
        let canUseDocuments = store.showingTrash || store.workspaceMode == .documents
        let canUseStudySets = store.showingTrash || store.workspaceMode == .studySets || store.workspaceMode == .review
        guard canUseDocuments || canUseStudySets else { return false }

        switch libraryShelfFocus {
        case .document(let id)?:
            if canUseDocuments, let document = selectedVisibleDocument(), document.id == id {
                quickInfoTarget = .document(document)
                return true
            }
        case .studySet(let id)?:
            if canUseStudySets, let studySet = selectedVisibleStudySet(), studySet.id == id {
                quickInfoTarget = .studySet(studySet)
                return true
            }
        case nil:
            break
        }

        if canUseStudySets, let studySet = selectedVisibleStudySet() {
            libraryShelfFocus = .studySet(studySet.id)
            quickInfoTarget = .studySet(studySet)
            return true
        }
        if canUseDocuments, let document = selectedVisibleDocument() {
            libraryShelfFocus = .document(document.id)
            quickInfoTarget = .document(document)
            return true
        }
        libraryShelfFocus = nil
        return false
    }

    func handleShelfArrowKey(keyCode: UInt16, extendRange: Bool) -> Bool {
        guard !store.showingTrash else { return false }
        let columnCount: Int
        switch store.workspaceMode {
        case .review: columnCount = Self.readerReviewDeckColumnCount(stageWidth: libraryStageWidth)
        case .studySets: columnCount = Self.readerStudySetColumnCount(stageWidth: libraryStageWidth)
        default: columnCount = Self.readerAdaptiveShelfColumnCount(stageWidth: libraryStageWidth)
        }
        let usesGridColumns = store.libraryViewStyle == .grid
        let verticalStride = usesGridColumns ? columnCount : 1
        let delta: Int
        switch keyCode {
        case 123: delta = -1
        case 124: delta = 1
        case 126: delta = -verticalStride
        case 125: delta = verticalStride
        default: return false
        }

        if store.workspaceMode == .documents {
            let ids = filteredDocuments.map(\.id)
            let selected = store.selectedDocumentIDs.intersection(Set(ids))
            store.selectedDocumentIDs = selected
            guard !ids.isEmpty else {
                anchorDocumentID = nil
                libraryShelfFocus = nil
                return false
            }
            let currentID: String?
            if case .document(let focusedID)? = libraryShelfFocus, selected.contains(focusedID) {
                currentID = focusedID
            } else {
                currentID = ids.first(where: { selected.contains($0) })
            }
            let nextIndex: Int
            if let currentID, let currentIndex = ids.firstIndex(of: currentID) {
                nextIndex = max(0, min(ids.count - 1, currentIndex + delta))
            } else {
                nextIndex = 0
            }
            let nextID = ids[nextIndex]
            if extendRange {
                if let range = LibrarySelectionRange.resolve(
                    orderedIDs: ids,
                    selectedIDs: selected,
                    anchorID: anchorDocumentID,
                    targetID: nextID,
                    modifier: .extendRange,
                    fallbackAnchorID: currentID
                ) {
                    store.selectedDocumentIDs = range.selectedIDs
                    anchorDocumentID = range.anchorID
                }
            } else {
                store.selectedDocumentIDs = [nextID]
                anchorDocumentID = nextID
            }
            libraryShelfFocus = .document(nextID)
            return true
        }

        if store.workspaceMode == .studySets || store.workspaceMode == .review {
            let ids = filteredStudySets.map(\.id)
            let selected = store.selectedStudySetIDs.intersection(Set(ids))
            store.selectedStudySetIDs = selected
            guard !ids.isEmpty else {
                anchorStudySetID = nil
                libraryShelfFocus = nil
                return false
            }
            let currentID: String?
            if case .studySet(let focusedID)? = libraryShelfFocus, selected.contains(focusedID) {
                currentID = focusedID
            } else {
                currentID = ids.first(where: { selected.contains($0) })
            }
            let nextIndex: Int
            if let currentID, let currentIndex = ids.firstIndex(of: currentID) {
                nextIndex = max(0, min(ids.count - 1, currentIndex + delta))
            } else {
                nextIndex = 0
            }
            let nextID = ids[nextIndex]
            let allowRangeExtend = extendRange
            if allowRangeExtend {
                if let range = LibrarySelectionRange.resolve(
                    orderedIDs: ids,
                    selectedIDs: selected,
                    anchorID: anchorStudySetID,
                    targetID: nextID,
                    modifier: .extendRange,
                    fallbackAnchorID: currentID
                ) {
                    store.selectedStudySetIDs = range.selectedIDs
                    anchorStudySetID = range.anchorID
                }
            } else {
                store.selectedStudySetIDs = [nextID]
                anchorStudySetID = nextID
            }
            libraryShelfFocus = .studySet(nextID)
            return true
        }
        return false
    }
}


// MARK: - Production action-dispatch diagnostics

public struct LibraryInteractionDiagnosticReport: Codable, Sendable {
    public struct Check: Codable, Sendable {
        public let id: String
        public let passed: Bool
        public let expected: String
        public let actual: String
    }

    public let passed: Bool
    public let scope: String
    public let checks: [Check]
    public let notVerified: [String]
}

public enum LibraryInteractionDiagnostics {
    /// Exercises the dispatcher used by production cards with callback spies.
    /// Modifier values are supplied directly: no native event is posted, no view
    /// is rendered, and no workspace store is constructed or mutated.
    @MainActor
    public static func run() throws -> LibraryInteractionDiagnosticReport {
        let scenarios: [Scenario] = [
            Scenario(id: "browse.primary", flags: [], action: .open),
            Scenario(id: "browse.command", flags: .command, action: .toggleSelection, selection: .toggle),
            Scenario(id: "browse.shift", flags: .shift, action: .extendSelection, selection: .extendRange),
            Scenario(
                id: "browse.command-shift", flags: [.command, .shift],
                action: .extendSelectionAdditively, selection: .extendRangeAdditively
            ),
            Scenario(id: "batch.primary", batch: true, flags: [], action: .toggleSelection, selection: .toggle),
            Scenario(
                id: "batch.shift", batch: true, flags: .shift,
                action: .extendSelection, selection: .extendRange
            ),
            Scenario(id: "trash.primary", trashed: true, flags: [], action: .replaceSelection, selection: .replace),
            Scenario(
                id: "trash.command", trashed: true, flags: .command,
                action: .toggleSelection, selection: .toggle
            ),
            Scenario(
                id: "trash.shift", trashed: true, flags: .shift,
                action: .extendSelection, selection: .extendRange
            ),
            Scenario(id: "context.control", flags: .control, action: .ignore),
            Scenario(
                id: "context.control-overrides-batch-shift", batch: true,
                flags: [.control, .shift], action: .ignore
            ),
            Scenario(
                id: "context.control-overrides-trash-command", trashed: true,
                flags: [.control, .command], action: .ignore
            ),
            Scenario(id: "browse.caps-lock", flags: .capsLock, action: .open),
            Scenario(id: "browse.option", flags: .option, action: .open),
            Scenario(id: "browse.caps-lock-option", flags: [.capsLock, .option], action: .open),
            Scenario(
                id: "browse.command-option", flags: [.command, .option],
                action: .toggleSelection, selection: .toggle
            )
        ]

        let checks = scenarios.map { scenario -> LibraryInteractionDiagnosticReport.Check in
            var openCalls = 0
            var selections: [LibrarySelectionModifier] = []
            let action = LibraryPrimaryActionPolicy.perform(
                isBatchMode: scenario.batch,
                isTrashed: scenario.trashed,
                modifierFlags: scenario.flags,
                onSelect: { selections.append($0) },
                onOpen: { openCalls += 1 }
            )
            let expectedOpenCalls = scenario.action == .open ? 1 : 0
            let expectedSelections = scenario.selection.map { [$0] } ?? []
            return LibraryInteractionDiagnosticReport.Check(
                id: scenario.id,
                passed: action == scenario.action
                    && openCalls == expectedOpenCalls
                    && selections == expectedSelections,
                expected: describe(
                    action: scenario.action, openCalls: expectedOpenCalls,
                    selections: expectedSelections
                ),
                actual: describe(action: action, openCalls: openCalls, selections: selections)
            )
        }

        return LibraryInteractionDiagnosticReport(
            passed: !checks.isEmpty && checks.allSatisfy(\.passed),
            scope: "library.primaryAction.dispatcher.callbackSpies",
            checks: checks,
            notVerified: [
                "AppKit/SwiftUI hit routing",
                "Nested menu isolation",
                "Workspace store transitions",
                "Visual rendering and theme alignment"
            ]
        )
    }

    private struct Scenario {
        let id: String
        var batch: Bool = false
        var trashed: Bool = false
        let flags: NSEvent.ModifierFlags
        let action: LibraryPrimaryAction
        var selection: LibrarySelectionModifier? = nil
    }

    private static func describe(
        action: LibraryPrimaryAction,
        openCalls: Int,
        selections: [LibrarySelectionModifier]
    ) -> String {
        let selected = selections.map { modifier -> String in
            switch modifier {
            case .replace: return "replace"
            case .toggle: return "toggle"
            case .extendRange: return "extendRange"
            case .extendRangeAdditively: return "extendRangeAdditively"
            }
        }.joined(separator: ",")
        return "action=\(action.rawValue); openCalls=\(openCalls); selections=[\(selected)]"
    }
}
