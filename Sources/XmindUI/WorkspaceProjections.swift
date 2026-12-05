import SwiftUI
import AppKit
import Combine
import XmindCore

@MainActor final class WorkspaceTextHistory: ObservableObject {
    private struct Capabilities: Equatable {
        let canUndo: Bool
        let canRedo: Bool
    }
    @Published private var capabilities: Capabilities? = nil
    private weak var observedWindow: NSWindow?
    private var responderObservation: NSKeyValueObservation?
    private var notifications: AnyCancellable?
    private var started=false
    private weak var store:MindStore?

    func start(store:MindStore) {
        self.store=store
        guard !started else { refresh();return }
        started=true
        // Reading canRedo can itself post a checkpoint. Observe completed changes only.
        let names:[Notification.Name]=[
            NSText.didBeginEditingNotification, NSText.didChangeNotification,
            NSText.didEndEditingNotification, NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.didResignMainNotification, .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange
        ]
        notifications=Publishers.MergeMany(names.map {
            NotificationCenter.default.publisher(for:$0)
        }).sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        refresh()
    }

    func stop() {
        started=false
        notifications=nil
        responderObservation?.invalidate()
        responderObservation=nil
        observedWindow=nil
        store=nil
        if capabilities != nil {capabilities=nil}
    }

    private func activeEditor()->NSTextView? {
        WorkspaceInputCommit.activeTextEditor(store:store)
    }

    private func refresh() {
        guard started else{return}
        let window=WorkspaceInputCommit.hostWindow(store:store)
        if observedWindow !== window {
            responderObservation?.invalidate()
            responderObservation=nil
            observedWindow=window
            responderObservation=window?.observe(\.firstResponder,options:[.new]) { [weak self] _,_ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
        let next=store.map { store in
            Capabilities(canUndo:WorkspaceInputCommit.canChangeHistory(redo:false,store:store),
                         canRedo:WorkspaceInputCommit.canChangeHistory(redo:true,store:store))
        }
        if next != capabilities {capabilities=next}
    }

    func canUndo(store:MindStore)->Bool {
        WorkspaceInputCommit.canChangeHistory(redo:false,store:store)
    }
    func canRedo(store:MindStore)->Bool {
        WorkspaceInputCommit.canChangeHistory(redo:true,store:store)
    }

    func changeHistory(redo:Bool,store:MindStore) {
        WorkspaceInputCommit.changeHistory(redo:redo,store:store)
        refresh()
    }
}

/// Derived document content changes with revisions, not camera frames or hover.
/// Keep only the active sheet's projection; no deep model comparison is needed.
@MainActor final class WorkspaceDerivedContent: ObservableObject {
    struct SearchOptions: Equatable {
        var caseSensitive = false
        var wholeWord = false
        var allSheets = false
    }

    struct SearchMatch: Equatable {
        let sheetIndex: Int
        let topic: Topic
        let titleMatches: Bool
    }

    struct SearchResult {
        let matches: [SearchMatch]
        let topics: [Topic]
        let indices: [UUID: Int]
        let titleCount: Int
    }

    private var storeID: ObjectIdentifier?
    private var sheetID: UUID?
    private var revision = -1
    private var topics: [Topic] = []
    private var topicsByID: [UUID: Topic] = [:]
    private var cachedWordCount = 0
    private var searchQuery: String?
    private var searchOptions = SearchOptions()
    private var searchResult = SearchResult(matches: [], topics: [], indices: [:], titleCount: 0)

    private func refresh(in store: MindStore) {
        let identity = ObjectIdentifier(store)
        let sheet = store.sheet
        guard storeID != identity || sheetID != sheet.id || revision != store.revision else { return }
        storeID = identity
        sheetID = sheet.id
        revision = store.revision
        topics = sheet.allTopics
        topicsByID.removeAll(keepingCapacity: true)
        topicsByID.reserveCapacity(topics.count)
        var words = 0
        for topic in topics {
            if topicsByID[topic.id] == nil { topicsByID[topic.id] = topic }
            words += topic.displayTitle.split { $0.isWhitespace || $0.isNewline }.count
            if !topic.notes.isEmpty {
                words += topic.notes.split { $0.isWhitespace || $0.isNewline }.count
            }
        }
        cachedWordCount = words
        searchQuery = nil
        searchResult = SearchResult(matches: [], topics: [], indices: [:], titleCount: 0)
    }

    func count(in store: MindStore) -> Int {
        refresh(in: store)
        return topics.count
    }

    func wordCount(in store: MindStore) -> Int {
        refresh(in: store)
        return cachedWordCount
    }

    func selectedTopic(in store: MindStore) -> Topic? {
        refresh(in: store)
        return store.selectedID.flatMap { topicsByID[$0] }
    }

    static func matchesText(_ text: String, query: String, options: SearchOptions) -> Bool {
        guard !query.isEmpty, !text.isEmpty else { return false }
        if options.wholeWord {
            let escaped = NSRegularExpression.escapedPattern(for: query)
            let pattern = "\\b" + escaped + "\\b"
            let regexOptions: NSRegularExpression.Options = options.caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: pattern, options: regexOptions) else { return false }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.firstMatch(in: text, options: [], range: range) != nil
        }
        let compareOptions: String.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
        return text.range(of: query, options: compareOptions) != nil
    }

    static func replaceText(_ text: String, query: String, with replacement: String, options: SearchOptions) -> String {
        guard !query.isEmpty else { return text }
        if options.wholeWord {
            let escaped = NSRegularExpression.escapedPattern(for: query)
            let pattern = "\\b" + escaped + "\\b"
            let regexOptions: NSRegularExpression.Options = options.caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: pattern, options: regexOptions) else { return text }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let template = NSRegularExpression.escapedTemplate(for: replacement)
            return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
        }
        let compareOptions: String.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive]
        return text.replacingOccurrences(of: query, with: replacement, options: compareOptions)
    }

    func search(in store: MindStore, options: SearchOptions = SearchOptions()) -> SearchResult {
        refresh(in: store)
        let query = store.query
        guard searchQuery != query || searchOptions != options else { return searchResult }
        searchQuery = query
        searchOptions = options
        guard !query.isEmpty else {
            searchResult = SearchResult(matches: [], topics: [], indices: [:], titleCount: 0)
            return searchResult
        }
        var matches: [SearchMatch] = []
        var matchedTopics: [Topic] = []
        var indices: [UUID: Int] = [:]
        var titleCount = 0

        let sheetIndices = options.allSheets ? Array(store.workbook.sheets.indices) : [store.sheetIndex]
        for sIdx in sheetIndices {
            guard store.workbook.sheets.indices.contains(sIdx) else { continue }
            let sheetTopics = sIdx == store.sheetIndex ? topics : store.workbook.sheets[sIdx].allTopics
            for topic in sheetTopics {
                let titleMatches = Self.matchesText(topic.displayTitle, query: query, options: options)
                let notesMatch = Self.matchesText(topic.notes, query: query, options: options)
                let calloutMatch = topic.callout.map { Self.matchesText($0, query: query, options: options) } ?? false
                let linkMatch = topic.link.map { Self.matchesText($0, query: query, options: options) } ?? false
                let labelMatch = topic.labels.contains { Self.matchesText($0, query: query, options: options) }
                let markerMatch = topic.markers.contains { Self.matchesText($0, query: query, options: options) }
                guard titleMatches || notesMatch || calloutMatch || linkMatch || labelMatch || markerMatch else { continue }
                if indices[topic.id] == nil { indices[topic.id] = matches.count }
                matches.append(SearchMatch(sheetIndex: sIdx, topic: topic, titleMatches: titleMatches))
                matchedTopics.append(topic)
                if titleMatches { titleCount += 1 }
            }
        }
        searchResult = SearchResult(matches: matches, topics: matchedTopics, indices: indices, titleCount: titleCount)
        return searchResult
    }
}
