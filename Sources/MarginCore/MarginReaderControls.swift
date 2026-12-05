import Foundation

/// A fresh identity allows the same selected phrase to be handed to Research repeatedly.
public struct MarginResearchQueryRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let query: String
    public let issuedAt: Date

    public init(id: UUID = UUID(), query: String, issuedAt: Date = Date()) {
        self.id = id
        self.query = query
        self.issuedAt = issuedAt
    }
}

public enum ResearchBrowserAction: String, Codable, CaseIterable, Sendable {
    case search, back, forward, reload, stop
    case savePDF = "save-pdf"
}

public struct ResearchBrowserCommandRequest: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let action: ResearchBrowserAction
    public let query: String?
    public let outputPath: String?
    public let issuedAt: Date
    public let owner: ActiveWorkspaceRoute
}

public enum ResearchBrowserCommandStatus: String, Codable, Sendable {
    case queued, executed, failed
}

public struct ResearchBrowserCommandResult: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let action: ResearchBrowserAction
    public let status: ResearchBrowserCommandStatus
    public let message: String
    public let outputPath: String?
    public let completedAt: Date?
}

/// Current live reader state. Page is one-based (zero without a document);
/// pageIndex and IPC page commands use the existing zero-based page convention.
public struct ReaderEPUBTypographyState: Codable, Equatable, Sendable {
    public let font: String
    public let fontSize: Double
    public let lineSpacing: Double
    public let paragraphSpacing: Double
    public let margin: Double
    public let justified: Bool
}

public struct ReaderControlState: Codable, Equatable, Sendable {
    /// EPUB uses stable section IDs; viewport pages vary with typography and window size.
    public let positionUnit: String
    public let epub: ReaderEPUBTypographyState
    public let viewport: ReaderViewportAnchor?
    public let documentID: String?
    public let mode: String
    public let zoom: Double
    public let tool: String
    public let page: Int
    public let pageIndex: Int
    public let count: Int
    public let libraryVisible: Bool
    public let libraryEnabled: Bool
    public let tabsVisible: Bool
    public let tabsEnabled: Bool
    public let sidebarVisible: Bool
    public let sidebarEnabled: Bool
    public let sidebarTab: String
    public let inspectorVisible: Bool
    public let inspectorEnabled: Bool
    public let progressVisible: Bool
    public let progressEnabled: Bool
    public let immersive: Bool
    public let annotationsVisible: Bool
    public let brightness: Double
    public let canNavigateBack: Bool
    public let canNavigateForward: Bool
    public let studyLinkMode: String
    public let studyNavigatorVisible: Bool
    public let researchQuery: String?
    public let researchRequestID: String?
    public let researchBrowserRequestID: String?
    public let researchBrowserResult: ResearchBrowserCommandResult?
}

@MainActor
public extension MarginWorkspaceStore {
    var readerControlState: ReaderControlState {
        let document = readerControlDocument
        let count = max(0, document?.pageCount ?? 0)
        let index = min(max(0, count - 1), max(0, activePageIndex))
        let hasReader = readerControlReaderIsVisible
        let hasStudy = readerControlStudyIsMounted
        return ReaderControlState(
            positionUnit: document?.format == .epub ? "section" : "page",
            epub: ReaderEPUBTypographyState(
                font: readerEPUBFontFamily, fontSize: readerEPUBFontSize,
                lineSpacing: readerEPUBLineSpacing, paragraphSpacing: readerEPUBParagraphSpacing,
                margin: readerEPUBMargin, justified: readerEPUBJustified
            ),
            viewport: document.flatMap { readingHistoryEntry(documentID: $0.id, pageIndex: index).viewportAnchor },
            documentID: document?.id, mode: readerDisplayMode.rawValue,
            zoom: readerZoomScale, tool: readerToolMode.rawValue,
            page: count > 0 ? index + 1 : 0, pageIndex: index, count: count,
            libraryVisible: isDocumentLibrarySidebarOpen && isDocumentReaderVisible && hasReader && !isReaderImmersive,
            libraryEnabled: isDocumentLibrarySidebarOpen,
            tabsVisible: readerShowsDocumentTabs && hasReader && !isReaderImmersive,
            tabsEnabled: readerShowsDocumentTabs,
            sidebarVisible: isLeftDrawerOpen && hasReader && !isReaderImmersive,
            sidebarEnabled: isLeftDrawerOpen, sidebarTab: activeDrawerTab.rawValue,
            inspectorVisible: isResearchDrawerOpen && (hasReader || hasStudy) && !isReaderImmersive,
            inspectorEnabled: isResearchDrawerOpen,
            progressVisible: readerShowsProgress && hasReader && !isReaderImmersive,
            progressEnabled: readerShowsProgress, immersive: isReaderImmersive,
            annotationsVisible: readerShowsAnnotations, brightness: readerBrightness,
            canNavigateBack: hasReader && canNavigateReadingBack,
            canNavigateForward: hasReader && canNavigateReadingForward,
            studyLinkMode: studyLinkMode.rawValue, studyNavigatorVisible: isStudyNavigatorOpen && hasStudy,
            researchQuery: readerResearchOwnerIsMounted ? researchQueryRequest?.query : nil,
            researchRequestID: readerResearchOwnerIsMounted ? researchQueryRequest?.id.uuidString : nil,
            researchBrowserRequestID: readerResearchOwnerIsMounted ? researchBrowserCommandRequest?.id.uuidString : nil,
            researchBrowserResult: readerResearchOwnerIsMounted ? researchBrowserCommandResult : nil
        )
    }

    /// Commits through the typed catalog and publishes a revision observed by Research.
    func setResearchPreference(_ key: String, value: String) throws {
        let definition = try MarginPreferenceCatalog.definition(for: key)
        guard definition.category == "research" else {
            throw MarginPreferenceError.unknownKey(key)
        }
        try applyReaderControlPreferences([definition.key: value])
    }

    /// Publishes a typed command. A live browser consumer must explicitly complete it.
    @discardableResult
    func requestResearchBrowserAction(
        _ action: ResearchBrowserAction,
        query: String? = nil,
        outputPath: String? = nil
    ) throws -> ResearchBrowserCommandRequest {
        guard readerResearchOwnerIsMounted else {
            throw ReaderControlError.invalid("Browser actions require an active document or study workspace")
        }
        let cleanQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPath = outputPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        if action == .search, cleanQuery?.isEmpty != false {
            throw ReaderControlError.invalid("Browser search requires a nonempty query")
        }
        if action == .savePDF, cleanPath?.hasPrefix("/") != true {
            throw ReaderControlError.invalid("Save PDF requires an explicit absolute output path")
        }
        if action != .savePDF, cleanPath != nil {
            throw ReaderControlError.invalid("Only save-pdf accepts an output path")
        }
        let request = ResearchBrowserCommandRequest(
            id: UUID(), action: action, query: cleanQuery, outputPath: cleanPath,
            issuedAt: Date(), owner: activeRoute
        )
        isResearchDrawerOpen = true
        isReaderImmersive = false
        if action == .search, let cleanQuery { _ = requestResearch(query: cleanQuery) }
        researchBrowserCommandResult = ResearchBrowserCommandResult(
            requestID: request.id, action: action, status: .queued,
            message: "Waiting for the browser view to execute the request",
            outputPath: nil, completedAt: nil
        )
        researchBrowserCommandRequest = request
        return request
    }

    /// A stale view or an earlier navigation must never acknowledge a newer command.
    @discardableResult
    func completeResearchBrowserAction(
        requestID: UUID,
        success: Bool,
        message: String,
        outputPath: String? = nil
    ) -> Bool {
        guard let request = researchBrowserCommandRequest, request.id == requestID,
              request.owner == activeRoute, readerResearchOwnerIsMounted,
              researchBrowserCommandResult?.requestID == requestID,
              researchBrowserCommandResult?.status == .queued else { return false }
        var completedSuccessfully = success
        var completionMessage = message
        var savedPath: String?
        if success, request.action == .savePDF {
            let path = outputPath ?? request.outputPath
            if let path, path == request.outputPath,
               let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) {
                defer { try? handle.close() }
                if (try? handle.read(upToCount: 5)) == Data("%PDF-".utf8) {
                    savedPath = path
                } else {
                    completedSuccessfully = false
                    completionMessage = "Save PDF did not produce a readable PDF at the requested path"
                }
            } else {
                completedSuccessfully = false
                completionMessage = "Save PDF did not produce a file at the requested path"
            }
        }
        researchBrowserCommandResult = ResearchBrowserCommandResult(
            requestID: requestID, action: request.action,
            status: completedSuccessfully ? .executed : .failed,
            message: completionMessage, outputPath: savedPath, completedAt: Date()
        )
        return true
    }

    /// Selection text is captured before a renderer clears its native selection.
    /// This only updates local state; opening the drawer never starts a network request.
    @discardableResult
    func requestResearch(query: String) -> Bool {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, readerResearchOwnerIsMounted else { return false }
        researchQueryRequest = MarginResearchQueryRequest(query: clean)
        isResearchDrawerOpen = true
        isReaderImmersive = false
        return true
    }
}

@MainActor
extension MarginWorkspaceStore {
    func handleReaderControlIPCRequest(_ req: IPCRequest) -> IPCResponse {
        do {
            let command = (req.readerCommand ?? "status").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = (req.readerValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var preferences: [String: String] = [:]
            switch command {
            case "status", "settings":
                break
            case "mode":
                preferences["reader.display-mode"] = value
            case "tool":
                preferences["reader.tool-mode"] = value
            case "zoom":
                preferences["reader.zoom"] = value
            case "brightness":
                preferences["reader.brightness"] = value
            case "epub-font", "epub-font-size", "epub-line-spacing", "epub-paragraph-spacing", "epub-margin":
                preferences["reader." + command] = value
            case "epub-justified":
                preferences["reader.epub-justified"] = String(try readerControlBoolean(value, current: readerEPUBJustified))
            case "link-mode":
                preferences["study.link-mode"] = value
            case "library":
                preferences["reader.library-visible"] = String(try readerControlBoolean(value, current: isDocumentLibrarySidebarOpen))
            case "tabs":
                preferences["reader.shows-tabs"] = String(try readerControlBoolean(value, current: readerShowsDocumentTabs))
            case "progress":
                preferences["reader.shows-progress"] = String(try readerControlBoolean(value, current: readerShowsProgress))
            case "immersive":
                preferences["reader.immersive"] = String(try readerControlBoolean(value, current: isReaderImmersive))
            case "annotations":
                preferences["reader.shows-annotations"] = String(try readerControlBoolean(value, current: readerShowsAnnotations))
            case "inspector":
                preferences["reader.inspector-visible"] = String(try readerControlBoolean(value, current: isResearchDrawerOpen))
            case "sidebar":
                if let tab = ReaderDrawerTab.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame }) {
                    preferences["reader.navigator-tab"] = tab.rawValue
                    preferences["reader.navigator-visible"] = "true"
                } else {
                    preferences["reader.navigator-visible"] = String(try readerControlBoolean(value, current: isLeftDrawerOpen))
                }
            case "scroll":
                guard readerControlReaderIsVisible, let points = Double(value), points.isFinite,
                      readerViewportNavigationHandler?(.scroll(points)) == true else {
                    throw ReaderControlError.invalid("Scroll requires a mounted native reader and a finite point delta")
                }
            case "seek":
                guard readerControlReaderIsVisible, let fraction = Double(value), fraction.isFinite,
                      (0...1).contains(fraction), readerViewportNavigationHandler?(.seek(fraction)) == true else {
                    throw ReaderControlError.invalid("Seek requires a mounted native reader and a fraction in 0...1")
                }
            case "page":
                guard readerControlReaderIsVisible, let document = readerControlDocument else {
                    throw ReaderControlError.invalid("No visible reader document in the active workspace")
                }
                if let documentID = req.documentID, documentID != document.id {
                    throw ReaderControlError.invalid("Reader control targets the active document; open the requested document first")
                }
                guard document.pageCount > 0 else {
                    throw ReaderControlError.invalid("The active document has no readable pages")
                }
                if document.format == .epub {
                    let nativeCommand: ReaderViewportNavigationCommand?
                    switch value.lowercased() {
                    case "next": nativeCommand = .step(1)
                    case "previous", "prev": nativeCommand = .step(-1)
                    case "first": nativeCommand = .seek(0)
                    case "last": nativeCommand = .seek(1)
                    default: nativeCommand = nil
                    }
                    if let nativeCommand {
                        guard readerViewportNavigationHandler?(nativeCommand) == true else {
                            throw ReaderControlError.invalid("EPUB page stepping requires its mounted native layout")
                        }
                        break
                    }
                }
                let last = document.pageCount - 1
                let current = min(last, max(0, activePageIndex))
                let target: Int
                switch value.lowercased() {
                case "next": target = current < last ? current + 1 : last
                case "previous", "prev": target = max(0, current - 1)
                case "first": target = 0
                case "last": target = last
                default:
                    guard let supplied = req.pageIndex ?? Int(value), (0...last).contains(supplied) else {
                        throw ReaderControlError.invalid("Page index must be in 0...\(last), or next/previous/first/last")
                    }
                    target = supplied
                }
                if activePageIndex != target {
                    recordReadingJump(fromDocID: document.id, fromPage: activePageIndex)
                    updateDocumentProgress(documentID: document.id, pageIndex: target)
                    guard activePageIndex == target else {
                        throw ReaderControlError.invalid("Reading position could not be saved")
                    }
                    latestPulseJump = PulseJumpRequest(
                        studySetID: isDocumentReaderVisible ? nil : activeStudySet?.id,
                        documentID: document.id, pageIndex: target
                    )
                }
            case "history":
                guard readerControlReaderIsVisible else {
                    throw ReaderControlError.invalid("Reading history requires a visible reader in the active workspace")
                }
                switch value.lowercased() {
                case "back":
                    guard navigateReadingBack() else {
                        throw ReaderControlError.invalid("No available previous reading location")
                    }
                case "forward":
                    guard navigateReadingForward() else {
                        throw ReaderControlError.invalid("No available next reading location")
                    }
                default:
                    throw ReaderControlError.invalid("History direction must be back or forward")
                }
            case "browser":
                guard let action = req.researchBrowserAction else {
                    throw ReaderControlError.invalid("Missing typed researchBrowserAction")
                }
                let browserRequest = try requestResearchBrowserAction(
                    action, query: value.isEmpty ? nil : value, outputPath: req.researchBrowserOutputPath
                )
                return makeStatusIPCResponse(
                    id: req.id, message: "Research browser \(action.rawValue) queued as \(browserRequest.id.uuidString)"
                )
            case "research":
                guard readerResearchOwnerIsMounted else {
                    throw ReaderControlError.invalid("Research requires an active document or study workspace")
                }
                guard requestResearch(query: value) else { throw ReaderControlError.invalid("Research query must not be empty") }
            default:
                throw ReaderControlError.invalid("Unknown reader control '\(command)'")
            }
            if !preferences.isEmpty { try applyReaderControlPreferences(preferences) }
            // No application activation: live controls are safe for background automation.
            return makeStatusIPCResponse(id: req.id, message: "Reader \(command) applied")
        } catch {
            var response = makeStatusIPCResponse(id: req.id, message: error.localizedDescription)
            response.ok = false
            return response
        }
    }

    /// Models retained by a review or library route are not live reader owners.
    private var readerControlStudyIsMounted: Bool {
        guard case .studySet(let id) = activeRoute,
              let study = activeStudySet, !study.isTrashed, study.id == id else { return false }
        return true
    }

    private var readerControlDocument: MarginDocument? {
        guard let document = activeDocument, !document.isTrashed else { return nil }
        switch activeRoute {
        case .documentReader(let id):
            return document.id == id ? document : nil
        case .studySet:
            guard readerControlStudyIsMounted,
                  activeStudySet?.documentIDs.contains(document.id) == true else { return nil }
            return document
        case .library, .reviewDeck:
            return nil
        }
    }

    private var readerControlReaderIsVisible: Bool {
        guard readerControlDocument != nil else { return false }
        if isDocumentReaderVisible { return true }
        guard readerControlStudyIsMounted, let mode = activeStudySet?.viewMode else { return false }
        return mode == .docOnly || mode == .splitDocAndMindMap || mode == .splitDocAndOutline
    }

    private var readerResearchOwnerIsMounted: Bool {
        readerControlStudyIsMounted || (isDocumentReaderVisible && readerControlDocument != nil)
    }

    private func readerControlBoolean(_ value: String, current: Bool) throws -> Bool {
        switch value.lowercased() {
        case "toggle": return !current
        case "true", "1", "yes", "on", "show", "open": return true
        case "false", "0", "no", "off", "hide", "close": return false
        default: throw ReaderControlError.invalid("Expected true/false, show/hide, or toggle")
        }
    }
}

private enum ReaderControlError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}
