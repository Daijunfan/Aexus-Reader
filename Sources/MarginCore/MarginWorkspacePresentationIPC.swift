import Foundation

@MainActor
extension MarginWorkspaceStore {
    /// Resolves an explicit presentation owner before changing routes. An acknowledgement
    /// means the request was queued, not that SwiftUI has already displayed the surface.
    func handlePresentationIPCRequest(_ req: IPCRequest) -> IPCResponse {
        if let liveCommand = req.liveCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
           !liveCommand.isEmpty {
            return handleLiveCommandIPCRequest(req, command: liveCommand.lowercased())
        }
        do {
            guard let surface = req.presentation, let presenting = req.isPresented else {
                throw PresentationIPCError.invalid("Missing presentation or isPresented parameter")
            }
            let studyID = try presentationID(req.studySetID, name: "studySetID")
            let documentID = try presentationID(req.documentID, name: "documentID")
            let nodeID = try presentationID(req.nodeID, name: "nodeID")
            let folderID = try presentationID(req.folderID, name: "folderID")
            if surface == .librarySort {
                throw PresentationIPCError.invalid("Unsupported surface: library-sort is a native menu without a live presentation owner")
            }
            if !presenting {
                return try dismissPresentationIPC(
                    req, surface: surface, studyID: studyID,
                    documentID: documentID, nodeID: nodeID, folderID: folderID
                )
            }

            // Resolve and validate all targets first. Invalid requests must not navigate
            // or replace a previously queued presentation.
            var study = try studyID.map { try presentationStudy($0) }
            var document = try documentID.map { try presentationDocument($0) }
            let node: MindMapNode?
            if let nodeID {
                guard let found = database.getNode(id: nodeID) else {
                    throw PresentationIPCError.invalid("Node not found")
                }
                node = found
                _ = try presentationStudy(found.studySetID)
            } else {
                node = nil
            }
            let folder: CategoryFolder?
            if let folderID {
                guard let found = database.listFolders().first(where: { $0.id == folderID }) else {
                    throw PresentationIPCError.invalid("Folder not found")
                }
                folder = found
            } else {
                folder = nil
            }
            if let study, let node {
                try presentationRequire(node.studySetID == study.id, "Node does not belong to study set")
            }
            if let study, let document {
                try presentationRequire(study.documentIDs.contains(document.id), "Document is not mounted in study set")
            }
            if let node, let document {
                try presentationRequire(node.documentID == document.id, "Node and document targets conflict")
            }
            try presentationRequire(node == nil || surface == .cardEditor, "This surface does not accept a node target")

            var libraryMode: WorkspaceMode?
            var useStudyContext = false
            var useDocumentContext = false
            var useReviewContext = false
            var globalReview = false
            var requestedViewMode: StudyViewMode?

            switch surface {
            case .libraryNewFolder:
                try presentationRequire(study == nil && document == nil, "New folder accepts only an optional parent folder")
                libraryMode = workspaceMode == .studySets ? .studySets : .documents
            case .libraryRenameFolder:
                try presentationRequire(study == nil && document == nil, "Rename folder accepts only a folder target")
                try presentationRequire(folder != nil, "Missing folderID for folder rename")
                libraryMode = workspaceMode == .studySets ? .studySets : .documents
            case .libraryMove:
                try presentationRequire([studyID, documentID, folderID].compactMap { $0 }.count == 1,
                                        "Move requires exactly one source document, study set, or folder")
                libraryMode = study != nil ? .studySets : .documents
            case .libraryNewStudySet:
                try presentationRequire(study == nil, "New study set does not accept an existing study-set target")
                libraryMode = .studySets
            case .libraryDocumentInfo:
                try presentationRequire(study == nil && folder == nil, "Document info accepts only a document target")
                try presentationRequire(document != nil, "Missing documentID for document info")
                libraryMode = .documents
            case .libraryStudySetInfo:
                try presentationRequire(document == nil && folder == nil, "Study-set info accepts only a study-set target")
                try presentationRequire(study != nil, "Missing studySetID for study-set info")
                libraryMode = .studySets
            case .librarySort, .libraryFilter:
                try presentationRequire(study == nil && document == nil, "Library sort/filter accepts only an optional folder scope")
                libraryMode = workspaceMode == .studySets ? .studySets : .documents
            case .appearance, .omniSearch:
                try presentationRequire(folder == nil, "This surface does not accept a folder target")
                if study != nil {
                    useStudyContext = true
                } else if document != nil {
                    // A document target is an independent reader request. It must never
                    // locate/create a learning set just because the document belongs to one.
                    useDocumentContext = true
                } else {
                    switch activeRoute {
                    case .documentReader(let id):
                        document = try presentationDocument(id)
                        useDocumentContext = true
                    case .studySet(let id):
                        study = try presentationStudy(id)
                        useStudyContext = true
                    case .library(let section):
                        if surface == .appearance { libraryMode = section }
                    case .reviewDeck:
                        // Search is a global overlay. Review owns its own settings and
                        // statistics; there is no review appearance-popover owner.
                        try presentationRequire(surface == .omniSearch,
                                                "Appearance is not available in review mode; use review-settings")
                    }
                }
                if surface == .appearance, study?.viewMode == .reviewMode {
                    requestedViewMode = .splitDocAndMindMap
                }
            case .readerPenBox:
                try presentationRequire(folder == nil, "Reader pen box does not accept a folder target")
                let isCurrentStudyRoute: Bool
                if case .studySet = activeRoute { isCurrentStudyRoute = true }
                else { isCurrentStudyRoute = false }
                if study != nil || (document == nil && isCurrentStudyRoute) {
                    let targetStudy = try presentationStudyContext(study)
                    study = targetStudy
                    useStudyContext = true
                    if document == nil {
                        let currentID = activeStudySet?.id == targetStudy.id ? activeDocument?.id : nil
                        guard let candidate = currentID ?? targetStudy.activeDocumentID ?? targetStudy.documentIDs.first else {
                            throw PresentationIPCError.invalid("Missing document context for reader pen box")
                        }
                        document = try presentationDocument(candidate)
                    }
                    guard let document else {
                        throw PresentationIPCError.invalid("Missing document context for reader pen box")
                    }
                    try presentationRequire(targetStudy.documentIDs.contains(document.id), "Document is not mounted in study set")
                    if !presentationShowsReader(targetStudy.viewMode) {
                        requestedViewMode = .splitDocAndMindMap
                    }
                } else {
                    if document == nil, case .documentReader(let id) = activeRoute {
                        document = try presentationDocument(id)
                    }
                    try presentationRequire(document != nil, "Missing document context for reader pen box")
                    useDocumentContext = true
                }
            case .studyNavigator:
                try presentationRequire(document == nil && folder == nil, "Study navigator accepts only a study-set target")
                study = try presentationStudyContext(study)
                useStudyContext = true
            case .mindmapStyle, .mindmapFilter:
                try presentationRequire(folder == nil, "Mind-map surfaces do not accept a folder target")
                let targetStudy = try presentationStudyContext(study)
                study = targetStudy
                useStudyContext = true
                if let document {
                    try presentationRequire(targetStudy.documentIDs.contains(document.id), "Document is not mounted in study set")
                }
                if !presentationShowsMap(targetStudy.viewMode) {
                    requestedViewMode = targetStudy.viewMode == .docOnly || targetStudy.viewMode == .splitDocAndOutline
                        ? .splitDocAndMindMap : .mindMapOnly
                }
            case .cardEditor:
                try presentationRequire(folder == nil, "Card editor does not accept a folder target")
                guard let node else { throw PresentationIPCError.invalid("Missing nodeID for card editor") }
                if study == nil { study = try presentationStudy(node.studySetID) }
                let targetStudy = try presentationStudyContext(study)
                study = targetStudy
                useStudyContext = true
                try presentationRequire(node.studySetID == targetStudy.id, "Node does not belong to study set")
                if let document {
                    try presentationRequire(targetStudy.documentIDs.contains(document.id), "Document is not mounted in study set")
                }
                if !presentationShowsMap(targetStudy.viewMode) { requestedViewMode = .mindMapOnly }
            case .reviewSettings, .reviewStatistics, .reviewExport:
                try presentationRequire(document == nil && folder == nil, "Review surfaces accept only an optional study-set target")
                if study == nil {
                    switch activeRoute {
                    case .reviewDeck(let id), .studySet(let id):
                        study = try presentationStudy(id)
                    case .library, .documentReader:
                        break
                    }
                }
                if study != nil {
                    useReviewContext = true
                } else {
                    globalReview = true
                    if surface == .reviewExport {
                        try presentationRequire(!database.listStudySets(includeTrashed: false).isEmpty,
                                                "No study set is available for review export")
                    }
                }
            }

            if let document {
                if let index = documents.firstIndex(where: { $0.id == document.id }) { documents[index] = document }
                else { documents.append(document) }
            }
            if let study {
                if let index = studySets.firstIndex(where: { $0.id == study.id }) { studySets[index] = study }
                else { studySets.append(study) }
            }
            if let folder, !folders.contains(where: { $0.id == folder.id }) { folders.append(folder) }

            if let libraryMode {
                if activeRoute != .library(section: libraryMode) { openLibrary(section: libraryMode) }
                else { workspaceMode = libraryMode }
                showingTrash = false
                if surface != .libraryMove && surface != .libraryRenameFolder, let folder {
                    selectedFolderID = folder.id
                }
            } else if globalReview {
                if activeRoute != .library(section: .review) { openLibrary(section: .review) }
                else { workspaceMode = .review }
                showingTrash = false
            } else if useDocumentContext, let document {
                if activeRoute != .documentReader(documentID: document.id) || activeDocument?.id != document.id {
                    openDocument(document)
                }
                try presentationRequire(activeRoute == .documentReader(documentID: document.id)
                                        && activeDocument?.id == document.id, "Document reader could not be mounted")
            } else if useReviewContext, let study {
                if activeRoute != .reviewDeck(deckID: study.id) || activeStudySet?.id != study.id {
                    openReviewDeck(deckID: study.id)
                }
                try presentationRequire(activeRoute == .reviewDeck(deckID: study.id), "Review deck could not be mounted")
            } else if useStudyContext, let targetStudy = study {
                if activeRoute != .studySet(studySetID: targetStudy.id) || activeStudySet?.id != targetStudy.id {
                    openStudySet(targetStudy)
                }
                try presentationRequire(activeRoute == .studySet(studySetID: targetStudy.id)
                                        && activeStudySet?.id == targetStudy.id, "Study-set context could not be mounted")
                if let requestedViewMode, activeStudySet?.viewMode != requestedViewMode {
                    updateActiveStudySet { $0.viewMode = requestedViewMode }
                }
                if let document, activeDocument?.id != document.id { selectMountedDocument(document.id) }
                if let document {
                    try presentationRequire(activeDocument?.id == document.id, "Document context could not be mounted")
                }
                if let node {
                    try presentationRequire(nodes.contains(where: { $0.id == node.id }), "Node is not available in the mounted study set")
                }
            }

            if surface == .studyNavigator { isStudyNavigatorOpen = true }
            if surface == .omniSearch {
                isShortcutHUDPresented = false
                if let query = req.searchQuery { omniSearchQuery = query }
                isOmniSearchPresented = true
            }
            let request = MarginUIPresentationRequest(
                surface: surface,
                isPresented: true,
                studySetID: globalReview || useDocumentContext ? nil : study?.id,
                documentID: document?.id,
                nodeID: node?.id,
                folderID: folder?.id
            )
            uiPresentationRequest = request
            return presentationIPCResponse(req.id, ok: true,
                message: "Requested presentation for \(surface.rawValue); queued request \(request.id)")
        } catch {
            return presentationIPCResponse(req.id, ok: false, message: error.localizedDescription)
        }
    }

    /// Dismissal targets the mounted owner, not the lifetime of its former model.
    /// Never re-read an entity or navigate while closing a presentation.
    private func dismissPresentationIPC(
        _ req: IPCRequest,
        surface: MarginUIPresentationSurface,
        studyID: String?,
        documentID: String?,
        nodeID: String?,
        folderID: String?
    ) throws -> IPCResponse {
        try presentationRequire(nodeID == nil || surface == .cardEditor, "This surface does not accept a node target")
        switch surface {
        case .libraryNewFolder, .libraryRenameFolder, .libraryMove,
             .libraryNewStudySet, .libraryDocumentInfo, .libraryStudySetInfo, .libraryFilter:
            try presentationRequire(isLibraryVisible, "Library owner is not mounted")
            if surface == .libraryMove {
                try presentationRequire([studyID, documentID, folderID].compactMap { $0 }.count <= 1,
                                        "Move dismissal accepts at most one source target")
            }
        case .librarySort:
            throw PresentationIPCError.invalid("Unsupported surface: library-sort is a native menu without a live presentation owner")
        case .appearance, .omniSearch:
            try presentationRequire(folderID == nil, "This surface does not accept a folder target")
            if surface == .appearance {
                try presentationRequire(activeReviewDeckID == nil,
                                        "Appearance is not available in review mode; use review-settings")
            }
            if let studyID {
                try presentationRequire(presentationMountedStudyID == studyID, "Dismiss target is not the current study-set context")
            }
            if let documentID {
                try presentationRequire(activeDocument?.id == documentID, "Dismiss target is not the current document")
            }
        case .readerPenBox:
            try presentationRequire(folderID == nil, "Reader pen box does not accept a folder target")
            let hasReaderOwner = isDocumentReaderVisible
                || (presentationMountedStudyID != nil && activeReviewDeckID == nil
                    && activeStudySet.map { presentationShowsReader($0.viewMode) } == true)
            try presentationRequire(hasReaderOwner && activeDocument != nil, "Reader owner is not mounted")
            if let studyID {
                try presentationRequire(!isDocumentReaderVisible && presentationMountedStudyID == studyID,
                                        "Dismiss target is not the current study set")
            }
            if let documentID {
                try presentationRequire(activeDocument?.id == documentID, "Dismiss target is not the current document")
            }
        case .studyNavigator, .mindmapStyle, .mindmapFilter, .cardEditor:
            guard case .studySet(let currentStudyID) = activeRoute else {
                throw PresentationIPCError.invalid("Study workspace owner is not mounted")
            }
            try presentationRequire(folderID == nil, "This surface does not accept a folder target")
            if let studyID {
                try presentationRequire(currentStudyID == studyID, "Dismiss target is not the current study set")
            }
            if let documentID {
                try presentationRequire(activeDocument?.id == documentID, "Dismiss target is not the current document")
            }
            if surface == .cardEditor, let nodeID, let currentID = editingNodeID {
                try presentationRequire(nodeID == currentID, "Dismiss target is not the current card")
            }
        case .reviewSettings, .reviewStatistics, .reviewExport:
            try presentationRequire(documentID == nil && folderID == nil, "Review surfaces accept only a study-set context")
            let hasReviewOwner = activeReviewDeckID != nil || activeRoute == .library(section: .review)
            try presentationRequire(hasReviewOwner, "Review owner is not mounted")
            if let studyID {
                try presentationRequire(activeReviewDeckID == studyID, "Dismiss target is not the current review context")
            }
        }
        if surface == .studyNavigator { isStudyNavigatorOpen = false }
        if surface == .omniSearch { isOmniSearchPresented = false }
        let request = MarginUIPresentationRequest(
            surface: surface, isPresented: false, studySetID: studyID,
            documentID: documentID, nodeID: nodeID, folderID: folderID
        )
        uiPresentationRequest = request
        return presentationIPCResponse(req.id, ok: true,
            message: "Requested dismissal for \(surface.rawValue); queued request \(request.id)")
    }

    private var presentationMountedStudyID: String? {
        switch activeRoute {
        case .studySet(let id), .reviewDeck(let id): return id
        case .library, .documentReader: return nil
        }
    }

    private func presentationID(_ value: String?, name: String) throws -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        try presentationRequire(!trimmed.isEmpty, "Empty \(name) parameter")
        return trimmed
    }

    private func presentationStudy(_ id: String) throws -> StudySet {
        guard let study = database.getStudySet(id: id), !study.isTrashed else {
            throw PresentationIPCError.invalid("Study set not found or trashed")
        }
        return study
    }

    private func presentationDocument(_ id: String) throws -> MarginDocument {
        guard let document = database.getDocument(id: id), !document.isTrashed else {
            throw PresentationIPCError.invalid("Document not found or trashed")
        }
        return document
    }

    private func presentationStudyContext(_ explicit: StudySet?) throws -> StudySet {
        if let explicit { return explicit }
        guard let id = presentationMountedStudyID else {
            throw PresentationIPCError.invalid("Missing studySetID or active study-set context")
        }
        return try presentationStudy(id)
    }

    private func presentationShowsReader(_ mode: StudyViewMode) -> Bool {
        mode == .docOnly || mode == .splitDocAndMindMap || mode == .splitDocAndOutline
    }

    private func presentationShowsMap(_ mode: StudyViewMode) -> Bool {
        mode == .mindMapOnly || mode == .splitDocAndMindMap
    }

    private func presentationRequire(_ condition: Bool, _ message: String) throws {
        if !condition { throw PresentationIPCError.invalid(message) }
    }

    private func presentationIPCResponse(
        _ id: String,
        ok: Bool,
        message: String,
        liveInspection: LiveAppInspectionPayload? = nil
    ) -> IPCResponse {
        IPCResponse(
            id: id, ok: ok, message: message,
            activeWorkspaceMode: workspaceMode.rawValue,
            activeStudySetID: activeStudySet?.id,
            activeStudySetTitle: activeStudySet?.title,
            activeDocumentID: activeDocument?.id,
            activePageIndex: activePageIndex,
            focusedNodeID: focusedNodeID,
            activeTheme: theme.rawValue,
            visibleNodeCount: visibleMindMapNodeCount,
            activeRoute: activeRoute,
            activeReviewDeckID: activeReviewDeckID,
            isMindMapVisible: isMindMapVisible,
            openReaderDocumentIDs: openReaderDocuments.map(\.id),
            readerState: readerControlState,
            liveInspection: liveInspection
        )
    }

    // MARK: - Live-App Telemetry, Undo/Redo, Scroll, Highlight & Linkage IPC Handlers

    private func handleLiveCommandIPCRequest(_ req: IPCRequest, command: String) -> IPCResponse {
        let args = req.liveArgs ?? [:]
        switch command {
        case "inspect", "telemetry":
            let payload = buildLiveInspectionPayload()
            return presentationIPCResponse(req.id, ok: true, message: "Captured live app inspection telemetry", liveInspection: payload)

        case "cursor":
            #if canImport(AppKit)
            let window = MarginLiveTelemetryBridge.captureWindowTelemetry()
            let cursor = MarginLiveTelemetryBridge.captureSelectionAndCursorTelemetry()
            #else
            let window: LiveWindowTelemetry? = nil
            let cursor = LiveSelectionAndCursorTelemetry()
            #endif
            let payload = LiveAppInspectionPayload(window: window, selectionAndCursor: cursor)
            return presentationIPCResponse(req.id, ok: true, message: "Cursor: \(cursor.cursorKind) (isIBeam=\(cursor.cursorIsIBeam))", liveInspection: payload)

        case "viewport":
            let vp = buildLiveViewportTelemetry()
            let payload = LiveAppInspectionPayload(viewport: vp)
            return presentationIPCResponse(req.id, ok: true, message: "Viewport page \(vp.pageIndex + 1)/\(max(1, vp.pageCount)) scrollY=\(Int(vp.scrollY))/\(Int(vp.scrollableHeight))", liveInspection: payload)

        case "scroll":
            guard let document = activeDocument, !document.isTrashed,
                  req.documentID == nil || req.documentID == document.id else {
                return presentationIPCResponse(req.id, ok: false, message: "Scroll targets the active reader document")
            }
            let hasPage = req.pageIndex != nil || args["page"] != nil
            let selectorCount = (hasPage ? 1 : 0) + ["chapter", "fraction", "direction", "deltaY"].filter { args[$0] != nil }.count
            guard selectorCount == 1,
                  req.pageIndex == nil || args["page"] == nil || args["page"].flatMap(Int.init) == req.pageIndex else {
                return presentationIPCResponse(req.id, ok: false, message: "Specify exactly one of page, chapter, fraction, direction, or deltaY")
            }
            var routed = req
            routed.action = .readerControl
            if hasPage || args["chapter"] != nil {
                guard let page = req.pageIndex ?? (args["page"] ?? args["chapter"]).flatMap(Int.init),
                      args["chapter"] == nil || document.format == .epub else {
                    return presentationIPCResponse(req.id, ok: false, message: "Invalid page or EPUB chapter index")
                }
                routed.readerCommand = "page"
                routed.readerValue = String(page)
                routed.pageIndex = page
            } else if let fraction = args["fraction"] {
                routed.readerCommand = "seek"
                routed.readerValue = fraction
            } else if let delta = args["deltaY"] {
                routed.readerCommand = "scroll"
                routed.readerValue = delta
            } else {
                let directions = ["down": "next", "next": "next", "up": "previous", "prev": "previous",
                                  "previous": "previous", "top": "first", "first": "first", "bottom": "last", "last": "last"]
                guard let direction = args["direction"]?.lowercased(), let page = directions[direction] else {
                    return presentationIPCResponse(req.id, ok: false, message: "Unknown scroll direction")
                }
                routed.readerCommand = "page"
                routed.readerValue = page
            }
            let scrollRequest = LiveScrollRequest(
                deltaY: args["deltaY"].flatMap(Double.init),
                fraction: args["fraction"].flatMap(Double.init),
                pageIndex: req.pageIndex ?? args["page"].flatMap(Int.init),
                chapterIndex: args["chapter"].flatMap(Int.init),
                direction: args["direction"]
            )
            let prefersDirectScrollView = (document.format == .markdown || document.format == .image)
                && (scrollRequest.deltaY != nil || scrollRequest.fraction != nil || scrollRequest.direction != nil)
            #if canImport(AppKit)
            if prefersDirectScrollView, MarginLiveTelemetryBridge.scrollPrimaryReaderScrollView(scrollRequest) {
                let vp = buildLiveViewportTelemetry()
                return presentationIPCResponse(
                    req.id, ok: true,
                    message: "Scrolled live NSScrollView to scrollY=\(Int(vp.scrollY))/\(Int(vp.scrollableHeight))",
                    liveInspection: LiveAppInspectionPayload(viewport: vp)
                )
            }
            #endif

            var result = handleReaderControlIPCRequest(routed)
            #if canImport(AppKit)
            if !result.ok && (scrollRequest.deltaY != nil || scrollRequest.fraction != nil || scrollRequest.direction != nil) {
                if MarginLiveTelemetryBridge.scrollPrimaryReaderScrollView(scrollRequest) {
                    let vp = buildLiveViewportTelemetry()
                    return presentationIPCResponse(
                        req.id, ok: true,
                        message: "Scrolled live NSScrollView to scrollY=\(Int(vp.scrollY))/\(Int(vp.scrollableHeight))",
                        liveInspection: LiveAppInspectionPayload(viewport: vp)
                    )
                }
            }
            #endif
            result.liveInspection = LiveAppInspectionPayload(viewport: buildLiveViewportTelemetry())
            return result

        case "undo-status":
            let undo = buildLiveUndoTelemetry()
            let payload = LiveAppInspectionPayload(undo: undo)
            return presentationIPCResponse(req.id, ok: true, message: "canUndo=\(undo.canUndo) (\(undo.undoCount)), canRedo=\(undo.canRedo) (\(undo.redoCount))", liveInspection: payload)

        case "undo":
            let didUndo = MarginUndoManager.shared.undo(in: self)
            let undo = buildLiveUndoTelemetry()
            let linkage = buildLiveLinkageTelemetry()
            let payload = LiveAppInspectionPayload(undo: undo, linkage: linkage)
            if !didUndo {
                return presentationIPCResponse(req.id, ok: false, message: "Nothing to undo in current workspace", liveInspection: payload)
            }
            return presentationIPCResponse(req.id, ok: true, message: "Performed live undo (remaining undo=\(undo.undoCount), redo=\(undo.redoCount))", liveInspection: payload)

        case "redo":
            let didRedo = MarginUndoManager.shared.redo(in: self)
            let undo = buildLiveUndoTelemetry()
            let linkage = buildLiveLinkageTelemetry()
            let payload = LiveAppInspectionPayload(undo: undo, linkage: linkage)
            if !didRedo {
                return presentationIPCResponse(req.id, ok: false, message: "Nothing to redo in current workspace", liveInspection: payload)
            }
            return presentationIPCResponse(req.id, ok: true, message: "Performed live redo (remaining undo=\(undo.undoCount), redo=\(undo.redoCount))", liveInspection: payload)

        case "highlight", "excerpt-create":
            guard let docID = req.documentID ?? activeDocument?.id,
                  let document = activeDocument, document.id == docID,
                  !document.isTrashed, readerAnnotationStudySetID != nil else {
                return presentationIPCResponse(req.id, ok: false, message: "No active or target document for live highlight")
            }
            let text = args["text"] ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return presentationIPCResponse(req.id, ok: false, message: "Missing non-empty text for live highlight")
            }
            let pageIdx = req.pageIndex ?? activePageIndex
            guard (0..<document.pageCount).contains(pageIdx) else {
                return presentationIPCResponse(req.id, ok: false, message: "Page is outside the active document")
            }
            let colorIdx = args["color"].flatMap(Int.init)
            if args["color"] != nil && (colorIdx == nil || !(0...15).contains(colorIdx!)) {
                return presentationIPCResponse(req.id, ok: false, message: "Invalid color index")
            }
            let rects: [CodableRect] = req.highlightRect.map { [$0] } ?? []
            let autoAddOverride: Bool?
            if let rawAuto = args["autoAdd"] {
                switch rawAuto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "true", "1", "yes", "on": autoAddOverride = true
                case "false", "0", "no", "off": autoAddOverride = false
                default:
                    return presentationIPCResponse(req.id, ok: false, message: "Invalid autoAdd value '\(rawAuto)' (expected true|false|on|off|1|0|yes|no)")
                }
            } else {
                autoAddOverride = nil
            }
            let (excerpt, node) = createExcerpt(
                documentID: docID,
                pageIndex: pageIdx,
                kind: .text,
                text: text,
                rects: rects,
                colorIndex: colorIdx,
                autoAddNode: autoAddOverride
            )
            guard let persisted = database.getExcerpt(id: excerpt.id),
                  persisted.documentID == docID,
                  persisted.studySetID == readerAnnotationStudySetID,
                  node == nil || database.getNode(id: node!.id) != nil else {
                return presentationIPCResponse(req.id, ok: false, message: "Highlight could not be persisted")
            }
            let payload = LiveAppInspectionPayload(
                undo: buildLiveUndoTelemetry(),
                linkage: buildLiveLinkageTelemetry(),
                createdExcerptID: excerpt.id,
                createdNodeID: node?.id
            )
            return presentationIPCResponse(req.id, ok: true, message: "Created live highlight \(excerpt.id)\(node.map { " linked to node \($0.id)" } ?? "")", liveInspection: payload)

        case "excerpt-recolor":
            guard let excerptID = req.excerptID,
                  let rawColor = args["color"], let color = Int(rawColor) else {
                return presentationIPCResponse(req.id, ok: false, message: "Missing excerpt or color index")
            }
            do {
                try recolorReaderExcerpt(id: excerptID, colorIndex: color)
                return presentationIPCResponse(req.id, ok: true, message: "Recolored excerpt with linked cards and undo", liveInspection: LiveAppInspectionPayload(undo: buildLiveUndoTelemetry(), linkage: buildLiveLinkageTelemetry()))
            } catch {
                return presentationIPCResponse(req.id, ok: false, message: error.localizedDescription)
            }

        case "excerpt-delete":
            guard let excerptID = req.excerptID else {
                return presentationIPCResponse(req.id, ok: false, message: "Missing excerpt ID")
            }
            do {
                try deleteReaderExcerpt(id: excerptID)
                return presentationIPCResponse(req.id, ok: true, message: "Deleted excerpt with linked-data cleanup and undo", liveInspection: LiveAppInspectionPayload(undo: buildLiveUndoTelemetry(), linkage: buildLiveLinkageTelemetry()))
            } catch {
                return presentationIPCResponse(req.id, ok: false, message: error.localizedDescription)
            }

        case "study-auto-add":
            guard case .studySet = activeRoute, let current = activeStudySet else {
                return presentationIPCResponse(req.id, ok: false, message: "No active study set to toggle auto-add-to-mindmap")
            }
            let raw = (args["value"] ?? "toggle").lowercased()
            let nextVal: Bool
            switch raw {
            case "true", "1", "yes", "on": nextVal = true
            case "false", "0", "no", "off": nextVal = false
            case "toggle": nextVal = !current.autoAddToMindMap
            default:
                return presentationIPCResponse(req.id, ok: false, message: "Invalid auto-add value '\(raw)' (expected on|off|toggle)")
            }
            updateActiveStudySet { $0.autoAddToMindMap = nextVal }
            guard activeStudySet?.id == current.id,
                  database.getStudySet(id: current.id)?.autoAddToMindMap == nextVal else {
                return presentationIPCResponse(req.id, ok: false, message: "Auto-add preference was not persisted")
            }
            let payload = LiveAppInspectionPayload(linkage: buildLiveLinkageTelemetry())
            return presentationIPCResponse(req.id, ok: true, message: "autoAddToMindMap=\(nextVal)", liveInspection: payload)

        case "tab-reorder":
            guard let docID = req.documentID else {
                return presentationIPCResponse(req.id, ok: false, message: "Missing documentID for tab-reorder")
            }
            let openIDs = openReaderDocuments.map(\.id)
            guard openIDs.contains(docID),
                  ["before", "after", "index"].filter({ args[$0] != nil }).count == 1 else {
                return presentationIPCResponse(req.id, ok: false, message: "An open reader tab and exactly one destination are required")
            }
            if let beforeID = args["before"], !beforeID.isEmpty {
                guard openIDs.contains(beforeID) else {
                    return presentationIPCResponse(req.id, ok: false, message: "Destination reader tab is not open")
                }
                moveReaderDocument(docID, before: beforeID)
            } else if let afterID = args["after"], !afterID.isEmpty {
                guard openIDs.contains(afterID) else {
                    return presentationIPCResponse(req.id, ok: false, message: "Destination reader tab is not open")
                }
                moveReaderDocument(docID, after: afterID)
            } else if let idxStr = args["index"], let idx = Int(idxStr) {
                let ids = openReaderDocuments.map(\.id)
                guard ids.contains(docID), !ids.isEmpty else {
                    return presentationIPCResponse(req.id, ok: false, message: "Reader tab '\(docID)' not open")
                }
                let clamped = max(0, min(ids.count - 1, idx))
                let targetID = ids[clamped]
                if targetID != docID {
                    if let cur = ids.firstIndex(of: docID), cur < clamped {
                        moveReaderDocument(docID, after: targetID)
                    } else {
                        moveReaderDocument(docID, before: targetID)
                    }
                }
            } else {
                return presentationIPCResponse(req.id, ok: false, message: "tab-reorder requires before, after, or index")
            }
            return presentationIPCResponse(req.id, ok: true, message: "Reordered reader tabs")

        case "verify-linkage":
            let linkage = buildLiveLinkageTelemetry()
            let payload = LiveAppInspectionPayload(viewport: buildLiveViewportTelemetry(), undo: buildLiveUndoTelemetry(), linkage: linkage)
            return presentationIPCResponse(req.id, ok: true, message: "Captured live MindMap<->Document linkage state", liveInspection: payload)

        case "list-controls", "controls":
            #if canImport(AppKit)
            guard let inv = MarginLiveTelemetryBridge.inspectLiveControls(filter: args["filter"]) else {
                return presentationIPCResponse(req.id, ok: false, message: "No live application window available to inspect controls")
            }
            let payload = LiveAppInspectionPayload(
                window: MarginLiveTelemetryBridge.captureWindowTelemetry(),
                controlsInventory: inv
            )
            return presentationIPCResponse(
                req.id, ok: true,
                message: "Enumerated \(inv.controls.count) live control(s) (nativePopUpButtonCount=\(inv.nativePopUpButtonCount), popoversOpen=\(inv.popoversOpen))",
                liveInspection: payload
            )
            #else
            return presentationIPCResponse(req.id, ok: false, message: "list-controls requires AppKit")
            #endif

        case "click":
            #if canImport(AppKit)
            let routeBefore = String(describing: activeRoute)
            let targetID = args["id"]
            let xVal = args["x"].flatMap(Double.init)
            let yVal = args["y"].flatMap(Double.init)
            var clickRes = MarginLiveTelemetryBridge.clickLiveControl(
                accessibilityID: targetID,
                x: xVal,
                y: yVal
            )
            clickRes.routeBefore = routeBefore
            clickRes.routeAfter = String(describing: activeRoute)
            let payload = LiveAppInspectionPayload(
                window: MarginLiveTelemetryBridge.captureWindowTelemetry(),
                clickResult: clickRes
            )
            return presentationIPCResponse(req.id, ok: clickRes.clicked, message: clickRes.message, liveInspection: payload)
            #else
            return presentationIPCResponse(req.id, ok: false, message: "click requires AppKit")
            #endif

        case "screenshot":
            guard let outPath = args["outputPath"], !outPath.isEmpty else {
                return presentationIPCResponse(req.id, ok: false, message: "Missing outputPath for live screenshot")
            }
            #if canImport(AppKit)
            let result = MarginLiveTelemetryBridge.captureLiveWindowPNG(to: outPath)
            let window = MarginLiveTelemetryBridge.captureWindowTelemetry()
            let payload = LiveAppInspectionPayload(window: window, screenshotPath: result.ok ? outPath : nil)
            return presentationIPCResponse(req.id, ok: result.ok, message: result.message, liveInspection: payload)
            #else
            return presentationIPCResponse(req.id, ok: false, message: "Live screenshot requires AppKit")
            #endif

        default:
            return presentationIPCResponse(req.id, ok: false, message: "Unknown live command '\(command)'")
        }
    }

    private func buildLiveViewportTelemetry() -> LiveViewportTelemetry {
        let doc = activeDocument
        if let published = MarginLiveTelemetryBridge.shared.currentPublishedViewport(),
           published.documentID == doc?.id {
            return published
        }
        #if canImport(AppKit)
        return MarginLiveTelemetryBridge.captureScrollViewViewportFallback(
            documentID: doc?.id,
            format: doc?.format.rawValue,
            pageIndex: activePageIndex,
            pageCount: doc?.pageCount ?? 0,
            zoomScale: readerZoomScale,
            displayMode: readerDisplayMode.rawValue
        )
        #else
        return LiveViewportTelemetry(
            documentID: doc?.id,
            format: doc?.format.rawValue,
            pageIndex: activePageIndex,
            pageCount: doc?.pageCount ?? 0,
            zoomScale: readerZoomScale,
            displayMode: readerDisplayMode.rawValue,
            source: "store"
        )
        #endif
    }

    private func buildLiveUndoTelemetry() -> LiveUndoTelemetry {
        let mgr = MarginUndoManager.shared
        let ownerKey = mgr.activeOwnerKey(in: self)
        let uStack = ownerKey.flatMap { mgr.undoStacks[$0] } ?? []
        let rStack = ownerKey.flatMap { mgr.redoStacks[$0] } ?? []
        return LiveUndoTelemetry(
            ownerKey: ownerKey,
            canUndo: mgr.canUndo(in: self),
            canRedo: mgr.canRedo(in: self),
            undoCount: uStack.count,
            redoCount: rStack.count,
            undoActionName: mgr.latestUndoActionName(in: self),
            redoActionName: mgr.latestRedoActionName(in: self),
            undoStackNames: uStack.map(\.actionName),
            redoStackNames: rStack.map(\.actionName),
            excerptCount: excerpts.count,
            nodeCount: nodes.count
        )
    }

    private func buildLiveLinkageTelemetry() -> LiveLinkageTelemetry {
        let linkedCount = excerpts.filter { $0.linkedNodeID != nil }.count
        return LiveLinkageTelemetry(
            studySetID: activeStudySet?.id,
            autoAddToMindMap: activeStudySet?.autoAddToMindMap,
            studyLinkMode: studyLinkMode.rawValue,
            activeDocumentID: activeDocument?.id,
            activePageIndex: activePageIndex,
            focusedNodeID: focusedNodeID,
            selectedNodeIDs: Array(selectedNodeIDs).sorted(),
            excerptCount: excerpts.count,
            linkedExcerptCount: linkedCount,
            nodeCount: nodes.count,
            lastPulseJumpDocumentID: latestPulseJump?.documentID,
            lastPulseJumpPageIndex: latestPulseJump?.pageIndex,
            lastPulseJumpExcerptID: latestPulseJump?.excerptID,
            lastPulseJumpNodeID: latestPulseJump?.nodeID,
            lastPulseJumpRect: latestPulseJump?.highlightRect
        )
    }

    private func buildLiveInspectionPayload() -> LiveAppInspectionPayload {
        #if canImport(AppKit)
        let window = MarginLiveTelemetryBridge.captureWindowTelemetry()
        let selCursor = MarginLiveTelemetryBridge.captureSelectionAndCursorTelemetry()
        #else
        let window: LiveWindowTelemetry? = nil
        let selCursor: LiveSelectionAndCursorTelemetry? = nil
        #endif
        return LiveAppInspectionPayload(
            window: window,
            viewport: buildLiveViewportTelemetry(),
            selectionAndCursor: selCursor,
            undo: buildLiveUndoTelemetry(),
            linkage: buildLiveLinkageTelemetry()
        )
    }
}

private enum PresentationIPCError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}
