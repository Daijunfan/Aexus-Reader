import Foundation
import CoreFoundation
import Combine
import SwiftUI
import AppKit
import Darwin
import notify


extension MarginWorkspaceStore {
    // MARK: - Live IPC Command Handler (CLI -> Running GUI)

    /// Tracks whether this process was launched/activated in the foreground by the user
    /// (Dock, Finder, `open`, etc.). Background launches (`open -g`) never become active
    /// until clicked, so IPC commands stay quietly in the background without stealing focus.
    public static var hasBeenUserActivated: Bool = false


    private func activateAppAsyncForIPC() {
        guard !MarginHeadlessRuntime.isHeadless else { return }
        guard NSApplication.shared.activationPolicy() != .prohibited else { return }
        guard Self.hasBeenUserActivated, !NSApplication.shared.isActive else { return }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        guard nowNs >= lastIPCActivateUptimeNs + 500_000_000 else { return }
        lastIPCActivateUptimeNs = nowNs
        DispatchQueue.main.async {
            if !MarginHeadlessRuntime.isHeadless
                && NSApplication.shared.activationPolicy() != .prohibited
                && Self.hasBeenUserActivated
                && !NSApplication.shared.isActive {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }

    func resolveCachedOrDBDocument(_ docID: String) -> MarginDocument? {
        if let cached = cachedReaderDocument(for: docID) {
            return documentApplyingPendingProgress(cached)
        }
        guard let fetched = database.getDocument(id: docID) else { return nil }
        let updated = documentApplyingPendingProgress(fetched)
        documents.append(updated)
        return updated
    }

    public func handleIPCRequest(_ req: IPCRequest) -> IPCResponse {
        switch req.action {
        case .ping, .status:
            return makeStatusIPCResponse(id: req.id, message: "Aexus MarginReader GUI running")

        case .openStudySet:
            guard let studySetID = req.studySetID,
                  let studySet = database.getStudySet(id: studySetID), !studySet.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "StudySet not found")
            }
            if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
            guard activeRoute == .studySet(studySetID: studySet.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Study workspace could not be opened")
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened study set \(studySet.title)")

        case .flushNotebookEditors:
            guard let path = req.liveArgs?["databasePath"] else { return .init(id: req.id, ok: false, message: "Missing library path") }
            func canonical(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }
            guard canonical(path) == canonical(database.databasePath), let owner = activeRoute.notebookVersionOwner else {
                return .init(id: req.id, ok: true, message: "No editor for this library")
            }
            if let studyID = req.studySetID, owner != .init(kind: .study, id: studyID) {
                return .init(id: req.id, ok: true, message: "The selected study is not being edited")
            }
            if let documentID = req.documentID, owner != .init(kind: .document, id: documentID) {
                return .init(id: req.id, ok: true, message: "The selected document is not being edited")
            }
            do {
                try flushNotebookVersionEditors(for: owner)
                return .init(id: req.id, ok: true, message: "Editor state saved")
            } catch { return .init(id: req.id, ok: false, message: error.localizedDescription) }

        case .openReviewDeck:
            guard let deckID = req.studySetID,
                  let deck = database.getStudySet(id: deckID), !deck.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "Review deck not found")
            }
            if activeRoute != .reviewDeck(deckID: deck.id) { openReviewDeck(deckID: deck.id) }
            guard activeRoute == .reviewDeck(deckID: deck.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Review workspace could not be opened")
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened review deck \(deck.title)")

        case .openDocument:
            guard let documentID = req.documentID,
                  let document = database.getDocument(id: documentID), !document.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "Document not found")
            }
            openDocument(document)
            guard activeRoute == .documentReader(documentID: document.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Document reader could not be opened")
            }
            if let pageIndex = req.pageIndex {
                explicitReaderOpenID = UUID()
                updateDocumentProgress(documentID: document.id, pageIndex: pageIndex)
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened document \(document.title)")

        case .selectReaderDocument:
            guard let documentID = req.documentID,
                  openReaderDocuments.contains(where: { $0.id == documentID }),
                  let document = database.getDocument(id: documentID), !document.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "Reader tab not found")
            }
            selectReaderDocument(documentID)
            guard activeRoute == .documentReader(documentID: documentID) else {
                return IPCResponse(id: req.id, ok: false, message: "Reader tab could not be selected")
            }
            return makeStatusIPCResponse(id: req.id, message: "Selected reader tab \(document.title)")

        case .closeReaderDocument:
            guard let documentID = req.documentID,
                  openReaderDocuments.contains(where: { $0.id == documentID }) else {
                return IPCResponse(id: req.id, ok: false, message: "Reader tab not found")
            }
            closeReaderDocument(documentID)
            return makeStatusIPCResponse(id: req.id, message: "Closed reader tab \(documentID)")

        case .jumpPDF:
            let priorReaderLocation = activeDocument.map { readingHistoryEntry(documentID: $0.id, pageIndex: activePageIndex) }
            let requestedExcerpt = req.excerptID.flatMap { database.getExcerpt(id: $0) }
            let explicitStudy: StudySet?
            if let studySetID = req.studySetID, !studySetID.isEmpty {
                guard let studySet = database.getStudySet(id: studySetID), !studySet.isTrashed else {
                    return IPCResponse(id: req.id, ok: false, message: "StudySet '\(studySetID)' not found")
                }
                explicitStudy = studySet
            } else {
                explicitStudy = nil
            }
            let fallbackDocumentID: String?
            if let studySet = explicitStudy {
                fallbackDocumentID = activeStudySet?.id == studySet.id
                    ? (activeDocument?.id ?? studySet.activeDocumentID ?? studySet.documentIDs.first)
                    : (studySet.activeDocumentID ?? studySet.documentIDs.first)
            } else {
                fallbackDocumentID = activeDocument?.id
            }
            guard let documentID = req.documentID ?? requestedExcerpt?.documentID ?? fallbackDocumentID,
                  let document = database.getDocument(id: documentID), !document.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "No available document")
            }
            if let studySet = explicitStudy {
                guard studySet.documentIDs.contains(document.id) else {
                    return IPCResponse(id: req.id, ok: false, message: "Document '\(document.id)' is not mounted in StudySet '\(studySet.title)'")
                }
                if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
                guard activeRoute == .studySet(studySetID: studySet.id) else {
                    return IPCResponse(id: req.id, ok: false, message: "Requested study workspace could not be opened")
                }
                selectMountedDocument(document.id)
            } else if case .studySet = activeRoute,
                      let studySet = activeStudySet, studySet.documentIDs.contains(document.id) {
                selectMountedDocument(document.id)
            } else if activeRoute != .documentReader(documentID: document.id) {
                // An unscoped document jump never searches for an arbitrary owner study.
                openDocument(document)
            }
            guard activeDocument?.id == document.id else {
                return IPCResponse(id: req.id, ok: false, message: "Document could not be mounted")
            }
            if case .studySet = activeRoute, let mode = activeStudySet?.viewMode,
               mode == .mindMapOnly || mode == .outlineOnly || mode == .reviewMode {
                updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
            }
            let matchingExcerpt = requestedExcerpt.flatMap { $0.documentID == document.id ? $0 : nil }
            let pageIndex = max(0, min(max(0, document.pageCount - 1), req.pageIndex ?? matchingExcerpt?.pageIndex ?? 0))
            if let priorReaderLocation,
               priorReaderLocation.documentID != document.id || priorReaderLocation.pageIndex != pageIndex {
                recordReadingJump(fromDocID: priorReaderLocation.documentID, fromPage: priorReaderLocation.pageIndex)
            }
            updateDocumentProgress(documentID: document.id, pageIndex: pageIndex)
            var highlightRect = req.highlightRect
            if highlightRect == nil, let excerpt = matchingExcerpt,
               excerpt.pageIndex == pageIndex, let first = excerpt.rects.first {
                let compatible = excerpt.rects.filter { $0.isNormalized == first.isNormalized }
                let merged = compatible.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
                highlightRect = CodableRect(merged, isNormalized: first.isNormalized)
            }
            latestPulseJump = PulseJumpRequest(
                studySetID: isDocumentReaderVisible ? nil : activeStudySet?.id,
                documentID: document.id, pageIndex: activePageIndex,
                highlightRect: highlightRect, excerptID: req.excerptID, nodeID: req.nodeID
            )
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Jumped to document \(document.id) page \(activePageIndex + 1)")

        case .focusNode:
            let target: MapTarget
            do {
                guard let selector = req.nodeID, let found = try mapTarget(selector, studyID: req.studySetID) else {
                    return IPCResponse(id: req.id, ok: false, message: "MindMap node not found in the requested StudySet")
                }
                target = found
            } catch { return IPCResponse(id: req.id, ok: false, message: error.localizedDescription) }
            if activeRoute == .studySet(studySetID: target.study.id) { reloadActiveStudySetContents(for: target.study) }
            jumpToMindMapNode(target)
            guard activeRoute == .studySet(studySetID: target.study.id) else {
                return IPCResponse(id: req.id, ok: false, message: "MindMap node could not be mounted")
            }
            if target.topicID != nil {
                if let source = target.sourceIDs.lazy.compactMap(database.getExcerpt(id:)).first(where: {
                    $0.studySetID == target.study.id && target.study.documentIDs.contains($0.documentID)
                        && database.getDocument(id: $0.documentID)?.isTrashed == false
                }) {
                    jumpToPDFSource(ofExcerpt: source, nodeID: target.id)
                }
            } else {
                jumpToPDFSource(ofNodeID: target.id)
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Focused node \(target.id)")

        case .setTheme:
            guard let requestedTheme = req.theme else {
                return IPCResponse(id: req.id, ok: false, message: "Missing theme parameter")
            }
            if theme != requestedTheme { theme = requestedTheme }
            return makeStatusIPCResponse(id: req.id, message: "Switched theme to \(requestedTheme.rawValue)")

        case .setViewMode, .setSplitOrientation:
            if req.action == .setViewMode, req.viewMode == nil {
                return IPCResponse(id: req.id, ok: false, message: "Missing viewMode parameter")
            }
            guard req.viewMode != nil || req.splitOrientation != nil || req.splitRatio != nil else {
                return IPCResponse(id: req.id, ok: false, message: "Missing split configuration")
            }
            if let ratio = req.splitRatio, !ratio.isFinite {
                return IPCResponse(id: req.id, ok: false, message: "Split ratio must be finite")
            }
            let requestedStudyID = req.studySetID.flatMap { $0.isEmpty ? nil : $0 } ?? activeStudySet?.id
            guard let studySetID = requestedStudyID,
                  var studySet = database.getStudySet(id: studySetID), !studySet.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "No active study set")
            }
            if req.viewMode == .reviewMode {
                // Review is navigation, not a persisted study layout.
                if let orientation = req.splitOrientation { studySet.splitOrientation = orientation }
                if let ratio = req.splitRatio, ratio.isFinite {
                    studySet.splitRatio = min(0.84, max(0.16, ratio))
                }
                if req.splitOrientation != nil || req.splitRatio?.isFinite == true {
                    do {
                        try performMutation { try database.upsertStudySet(studySet) }
                    } catch {
                        return IPCResponse(id: req.id, ok: false, message: error.localizedDescription)
                    }
                }
                openReviewDeck(deckID: studySet.id)
                guard activeRoute == .reviewDeck(deckID: studySet.id) else {
                    return IPCResponse(id: req.id, ok: false, message: "Review workspace could not be opened")
                }
                return makeStatusIPCResponse(id: req.id, message: "Opened review deck \(studySet.title)")
            }
            if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
            guard activeRoute == .studySet(studySetID: studySet.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Study workspace could not be opened")
            }
            updateActiveStudySet { current in
                if let mode = req.viewMode { current.viewMode = mode }
                if let orientation = req.splitOrientation { current.splitOrientation = orientation }
                if let ratio = req.splitRatio, ratio.isFinite {
                    current.splitRatio = min(0.84, max(0.16, ratio))
                }
            }
            guard activeRoute == .studySet(studySetID: studySet.id), let current = activeStudySet else {
                return IPCResponse(id: req.id, ok: false, message: "Study view could not be saved")
            }
            let matchesMode = req.viewMode.map { current.viewMode == $0 } ?? true
            let matchesOrientation = req.splitOrientation.map { current.splitOrientation == $0 } ?? true
            let matchesRatio = req.splitRatio.map { ratio in
                !ratio.isFinite || abs(current.splitRatio - min(0.84, max(0.16, ratio))) < 0.000_001
            } ?? true
            guard matchesMode && matchesOrientation && matchesRatio else {
                return IPCResponse(id: req.id, ok: false, message: "Study view could not be saved")
            }
            return makeStatusIPCResponse(id: req.id, message: "Updated study view and split configuration")

        case .setWorkspaceMode:
            let section = req.workspaceMode ?? .documents
            openLibrary(section: section)
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Switched library mode to \(section.rawValue)")

        case .reloadDatabase:
            reloadAll()
            if let pendingReviewUI = database.getSetting(forKey: "review.ui.command"),
               !pendingReviewUI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                contentMutationRevision &+= 1
            }
            return makeStatusIPCResponse(id: req.id, message: "Reloaded database state")

        case .readerControl:
            return handleReaderControlIPCRequest(req)

        case .setPresentation:
            return handlePresentationIPCRequest(req)

        case .search:
            let query = req.searchQuery ?? ""
            isShortcutHUDPresented = false
            omniSearchQuery = query
            isOmniSearchPresented = true
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened OmniSearch for '\(query)'")
        }
    }

    public var visibleMindMapNodeCount: Int {
        guard isMindMapVisible else { return 0 }
        if let native = studyXmindExportSelection, native.studyID == activeStudySet?.id,
           let count = native.visibleTopicCount { return count }
        return visibleMindMapNodes.count
    }

    func syncIPCStatusCache(recomputeVisibleCount: Bool = false) {
        guard !isApplyingRepositorySnapshot else { return }
        guard isDefaultStore else {
            MarginIPCStatusCache.shared.invalidateNonDefault()
            return
        }
        if recomputeVisibleCount {
            cachedVisibleNodeCount = visibleMindMapNodeCount
        }
        let snap = IPCResponse(
            id: "cached",
            ok: true,
            message: "Aexus MarginReader GUI running",
            activeWorkspaceMode: workspaceMode.rawValue,
            activeStudySetID: activeStudySet?.id,
            activeStudySetTitle: activeStudySet?.title,
            activeDocumentID: activeDocument?.id,
            activePageIndex: activePageIndex,
            focusedNodeID: focusedNodeID,
            activeTheme: theme.rawValue,
            visibleNodeCount: cachedVisibleNodeCount,
            activeRoute: activeRoute,
            activeReviewDeckID: activeReviewDeckID,
            isMindMapVisible: isMindMapVisible,
            openReaderDocumentIDs: openReaderDocuments.map(\.id),
            readerState: readerControlState
        )
        MarginIPCStatusCache.shared.update(snap)
    }

    func makeStatusIPCResponse(id: String, message: String) -> IPCResponse {
        let vCount = visibleMindMapNodeCount
        if isDefaultStore {
            cachedVisibleNodeCount = vCount
        }
        let resp = IPCResponse(
            id: id,
            ok: true,
            message: message,
            activeWorkspaceMode: workspaceMode.rawValue,
            activeStudySetID: activeStudySet?.id,
            activeStudySetTitle: activeStudySet?.title,
            activeDocumentID: activeDocument?.id,
            activePageIndex: activePageIndex,
            focusedNodeID: focusedNodeID,
            activeTheme: theme.rawValue,
            visibleNodeCount: vCount,
            activeRoute: activeRoute,
            activeReviewDeckID: activeReviewDeckID,
            isMindMapVisible: isMindMapVisible,
            openReaderDocumentIDs: openReaderDocuments.map(\.id),
            readerState: readerControlState
        )
        if isDefaultStore {
            MarginIPCStatusCache.shared.update(resp)
        }
        return resp
    }
}
