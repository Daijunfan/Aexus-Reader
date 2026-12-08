import AppKit
import Combine
import AexusCore
import MindMapCore
import MindMapCodec
import MindMapUI

@MainActor
final class StudyMindMapSession: ObservableObject {
    enum PersistencePolicy: Equatable {
        case coalescedAsync(debounceMilliseconds: Int = 180)
        case synchronous

        static var `default`: PersistencePolicy {
            .coalescedAsync(debounceMilliseconds: 180)
        }
    }

    private struct SaveOutcome: Sendable {
        let generation: UInt64
        let sheetID: UUID
        let savedRevision: Int?
        let errorMessage: String?
        let skipped: Bool
    }

    /// Serializes JSON encoding and SQLite optimistic-revision writes off the main thread.
    /// Accessed exclusively on `queue` (except `latestSequence`, guarded by `sequenceLock`).
    private final class WriteCoordinator: @unchecked Sendable {
        let queue = DispatchQueue(label: "com.aexus.reader.studyMindMapSave", qos: .userInitiated)
        private let sequenceLock = NSLock()
        private var _latestSequence: UInt64 = 0

        var revision: Int?
        var hasConflict = false
        var lastError: String?
        var generation: UInt64 = 0

        func nextSequence() -> UInt64 {
            sequenceLock.lock()
            defer { sequenceLock.unlock() }
            _latestSequence &+= 1
            return _latestSequence
        }

        func isSuperseded(_ sequence: UInt64) -> Bool {
            sequenceLock.lock()
            defer { sequenceLock.unlock() }
            return _latestSequence > sequence
        }
    }

    nonisolated private static let conflictMessage = "学习集已有其他修改，当前编辑已保留在草稿中。"

    @Published private(set) var editor: MindStore?
    @Published private(set) var errorMessage: String?
    private let database: AexusDatabase
    private let study: StudySet
    private let persistencePolicy: PersistencePolicy
    var studyID: String { study.id }
    private var revision: Int?
    private var captures: Set<String> = []
    private var edits: AnyCancellable?
    private var lifecycleCancellables: Set<AnyCancellable> = []
    private var isApplyingExternalEdit = false
    private var lastSheetID: UUID?
    private var hasPendingSave = false
    private var saveGeneration: UInt64 = 0
    private var debounceWorkItem: DispatchWorkItem?
    private let writer = WriteCoordinator()

    init(study: StudySet, database: AexusDatabase, persistencePolicy: PersistencePolicy = .default) {
        self.study = study
        self.database = database
        self.persistencePolicy = persistencePolicy
        observeLifecycleNotifications()
    }

    deinit {
        debounceWorkItem?.cancel()
    }

    private func observeLifecycleNotifications() {
        let center = NotificationCenter.default
        center.publisher(for: NSApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.flushAsyncOnResignActive() }
            .store(in: &lifecycleCancellables)
        center.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.flushSave() }
            .store(in: &lifecycleCancellables)
    }

    /// Cancels any pending debounce timer and dispatches an off-main-thread save
    /// so Cmd+Tab / app deactivation persists edits without stalling the UI thread.
    private func flushAsyncOnResignActive() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let editor, editor.sheet.id != lastSheetID {
            hasPendingSave = true
        }
        dispatchBackgroundSave()
    }

    func open() {
        guard editor == nil else { return }
        do {
            let saved = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: database)
            let mind = MindStore(workbook: saved.workbook)
            revision = saved.revision
            captures = StudyMindMapMigration.captureIDs(in: saved.workbook)
            lastSheetID = mind.sheet.id
            hasPendingSave = false
            saveGeneration &+= 1
            let gen = saveGeneration
            let rev = saved.revision
            writer.queue.sync {
                writer.revision = rev
                writer.hasConflict = false
                writer.lastError = nil
                writer.generation = gen
            }
            editor = mind
            errorMessage = nil
            edits = mind.$revision.dropFirst().sink { [weak self] _ in
                self?.handleEditorMutation()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleEditorMutation() {
        guard !isApplyingExternalEdit, editor != nil else { return }
        switch persistencePolicy {
        case .synchronous:
            _ = flushSave(force: true)
        case .coalescedAsync(let debounceMs):
            scheduleCoalescedSave(debounceMilliseconds: max(0, debounceMs))
        }
    }

    private func scheduleCoalescedSave(debounceMilliseconds: Int) {
        guard !isApplyingExternalEdit, editor != nil, errorMessage == nil else { return }
        hasPendingSave = true
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.dispatchBackgroundSave()
            }
        }
        debounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(debounceMilliseconds), execute: work)
    }

    private func dispatchBackgroundSave() {
        debounceWorkItem = nil
        guard !isApplyingExternalEdit, let editor, errorMessage == nil, hasPendingSave else { return }
        var workbook = editor.workbookForSaving
        StudyMindMapMigration.recordCaptures(captures, in: &workbook)
        let snapshot = workbook
        let sheetID = editor.sheet.id
        let gen = saveGeneration
        let seq = writer.nextSequence()
        let studyID = study.id
        let db = database
        let writer = self.writer
        hasPendingSave = false

        writer.queue.async { [weak self] in
            let outcome = Self.executeWrite(
                snapshot: snapshot,
                studyID: studyID,
                sheetID: sheetID,
                generation: gen,
                sequence: seq,
                allowCoalesceSkip: true,
                database: db,
                writer: writer
            )
            guard !outcome.skipped else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.applySaveOutcome(outcome)
                }
            }
        }
    }

    nonisolated private static func executeWrite(
        snapshot: Workbook,
        studyID: String,
        sheetID: UUID,
        generation: UInt64,
        sequence: UInt64,
        allowCoalesceSkip: Bool,
        database: AexusDatabase,
        writer: WriteCoordinator
    ) -> SaveOutcome {
        guard writer.generation == generation else {
            return SaveOutcome(generation: generation, sheetID: sheetID, savedRevision: nil, errorMessage: nil, skipped: true)
        }
        if writer.hasConflict {
            return SaveOutcome(generation: generation, sheetID: sheetID, savedRevision: nil,
                               errorMessage: writer.lastError ?? conflictMessage, skipped: false)
        }
        if allowCoalesceSkip && writer.isSuperseded(sequence) {
            return SaveOutcome(generation: generation, sheetID: sheetID, savedRevision: nil, errorMessage: nil, skipped: true)
        }
        do {
            let data = try JSONEncoder().encode(snapshot)
            guard let saved = try database.saveStudyMindMap(id: studyID, payload: data,
                                                             expectedRevision: writer.revision) else {
                writer.hasConflict = true
                writer.lastError = conflictMessage
                return SaveOutcome(generation: generation, sheetID: sheetID, savedRevision: nil,
                                   errorMessage: conflictMessage, skipped: false)
            }
            writer.revision = saved
            writer.lastError = nil
            return SaveOutcome(generation: generation, sheetID: sheetID, savedRevision: saved,
                               errorMessage: nil, skipped: false)
        } catch {
            writer.lastError = error.localizedDescription
            return SaveOutcome(generation: generation, sheetID: sheetID, savedRevision: nil,
                               errorMessage: error.localizedDescription, skipped: false)
        }
    }

    private func applySaveOutcome(_ outcome: SaveOutcome) {
        guard outcome.generation == saveGeneration else { return }
        if let savedRevision = outcome.savedRevision {
            revision = savedRevision
            lastSheetID = outcome.sheetID
            errorMessage = nil
        } else if let err = outcome.errorMessage {
            errorMessage = err
        }
    }

    private func drainBackgroundWrites() {
        let gen = saveGeneration
        let synced: (revision: Int?, error: String?) = writer.queue.sync {
            guard writer.generation == gen else { return (nil, nil) }
            return (writer.revision, writer.lastError)
        }
        if let rev = synced.revision {
            revision = rev
        }
        if let err = synced.error {
            errorMessage = err
        }
    }

    @discardableResult
    func save() -> Bool {
        flushSave(force: true)
    }

    /// Crash-safe synchronous flush: cancels any pending debounce timer, drains in-flight
    /// background writes in order, and synchronously persists any unsaved edits.
    @discardableResult
    func flushSave(force: Bool = false) -> Bool {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        guard !isApplyingExternalEdit, let editor else {
            drainBackgroundWrites()
            return false
        }
        let sheetChanged = editor.sheet.id != lastSheetID
        guard force || hasPendingSave || sheetChanged else {
            drainBackgroundWrites()
            return errorMessage == nil
        }
        var workbook = editor.workbookForSaving
        StudyMindMapMigration.recordCaptures(captures, in: &workbook)
        let snapshot = workbook
        let sheetID = editor.sheet.id
        let gen = saveGeneration
        let seq = writer.nextSequence()
        let studyID = study.id
        let db = database
        let writer = self.writer
        hasPendingSave = false

        let outcome = writer.queue.sync {
            Self.executeWrite(
                snapshot: snapshot,
                studyID: studyID,
                sheetID: sheetID,
                generation: gen,
                sequence: seq,
                allowCoalesceSkip: false,
                database: db,
                writer: writer
            )
        }
        applySaveOutcome(outcome)
        return outcome.savedRevision != nil
    }

    func saveSheetIfChanged() {
        guard let editor else { return }
        if hasPendingSave || editor.sheet.id != lastSheetID {
            _ = flushSave(force: editor.sheet.id != lastSheetID)
        } else {
            drainBackgroundWrites()
        }
    }

    /// An external CLI commit may arrive while the user is typing. The inline
    /// editor finishes first; an optimistic-write conflict leaves its draft in place.
    func refreshExternalChanges() {
        guard let editor, editor.editingID == nil, errorMessage == nil, !isApplyingExternalEdit else { return }
        if hasPendingSave {
            _ = flushSave(force: false)
            guard errorMessage == nil else { return }
        } else {
            drainBackgroundWrites()
            guard errorMessage == nil else { return }
        }
        do {
            guard let latest = try database.studyMindMapRevision(id: study.id), latest != revision,
                  let saved = try database.studyMindMap(id: study.id) else { return }
            applyExternal(try StudyMindMapMigration.decodeWorkbook(saved.payload), revision: saved.revision, to: editor)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyExternal(_ book: Workbook, revision: Int, to editor: MindStore) {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        hasPendingSave = false
        isApplyingExternalEdit = true
        defer { isApplyingExternalEdit = false }
        saveGeneration &+= 1
        let gen = saveGeneration
        writer.queue.sync {
            writer.revision = revision
            writer.hasConflict = false
            writer.lastError = nil
            writer.generation = gen
        }
        self.revision = revision
        captures = StudyMindMapMigration.captureIDs(in: book)
        editor.load(book, preservingView: true)
        lastSheetID = editor.sheet.id
        errorMessage = nil
    }

    func saveDraftAndReload(to url: URL) async throws {
        guard let editor else { throw StudyMindMapError.unavailableStudy }
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        drainBackgroundWrites()
        let localRevision = editor.revision
        var draft = editor.workbookForSaving
        StudyMindMapMigration.recordCaptures(captures, in: &draft)
        let snapshot = draft
        try await Task.detached(priority: .userInitiated) { try MindMapArchive.save(snapshot, to: url) }.value
        guard editor.revision == localRevision, editor.editingID == nil else {
            errorMessage = "草稿已另存，之后的编辑仍在当前窗口。"
            return
        }
        let saved = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: database)
        applyExternal(saved.workbook, revision: saved.revision, to: editor)
    }

    func receiveCaptures(_ excerpts: [Excerpt], asChildren: Bool) {
        guard let editor else { return }
        let additions = excerpts.filter {
            $0.studySetID == study.id && $0.linkedNodeID != nil && !captures.contains($0.id)
        }
        guard !additions.isEmpty else { return }
        let groups: [String: String]
        do { groups = try database.virtualExcerptGroups(studySetID: study.id) }
        catch { errorMessage = error.localizedDescription; return }
        captures.formUnion(additions.map(\.id))
        let topics = StudyMindMapMigration.pendingCaptureTopics(additions, in: editor.workbook, virtualGroups: groups)
        guard !topics.isEmpty else { save(); return }
        let parent = asChildren ? editor.selectedID : nil
        insert(topics, under: parent)
    }

    func addOrReveal(_ excerpt: Excerpt) {
        guard let editor else { return }
        if let match = matchingTopic(for: excerpt.id) {
            reveal(match.topicID)
            return
        }
        let source: Excerpt
        guard errorMessage == nil else { return }
        do {
            source = try database.virtualExcerptOrigin(for: excerpt.id) ?? excerpt
        } catch { errorMessage = error.localizedDescription; return }
        let existingIDs = Set(editor.workbook.sheets.flatMap { $0.allTopics.map(\.id) })
        let topic = StudyMindMapMigration.makeCaptureTopic(source, legacyID: source.linkedNodeID, existingIDs: existingIDs)
        insert([topic], under: editor.selectedID)
        reveal(topic.id)
    }

    func matchingTopic(for excerptID: String) -> (sheetIndex: Int, topicID: UUID)? {
        guard let editor else { return nil }
        let related: Set<String>
        do { related = try database.virtualExcerptGroupIDs(for: [excerptID]) }
        catch { errorMessage = error.localizedDescription; return nil }
        let indices = [editor.sheetIndex] + editor.workbook.sheets.indices.filter { $0 != editor.sheetIndex }
        for index in indices {
            if let topic = editor.workbook.sheets[index].allTopics.first(where: {
                !related.isDisjoint(with: StudyMindMapMigration.excerptIDs(for: $0))
            }) {
                return (index, topic.id)
            }
        }
        return nil
    }

    func focusLegacyTopic(_ nodeID: String) {
        guard let editor else { return }
        for sheet in editor.workbook.sheets {
            if let id = StudyMindMapMigration.legacyTopicID(nodeID, in: sheet) {
                reveal(id)
                return
            }
        }
    }

    func showLegacyCanvas(ownerID: String?) {
        guard let editor else { return }
        let index = ownerID.flatMap { id in
            editor.workbook.sheets.firstIndex { $0.extras[StudyMindMapMigration.legacyMapKey] == .string(id) }
        } ?? 0
        if index != editor.sheetIndex { editor.switchSheet(index) }
    }

    private func insert(_ topics: [Topic], under parentID: UUID?) {
        editor?.modifySheet { sheet in
            if let parentID, sheet.update(parentID, { parent in
                parent.children.append(contentsOf: topics)
                parent.collapsed = false
            }) {
                return
            }
            sheet.root.children.append(contentsOf: topics)
            sheet.root.collapsed = false
        }
    }

    @discardableResult
    func reveal(_ topicID: UUID) -> Bool {
        guard let editor, editor.editingID == nil, editor.navigateToTopic(id: topicID) else { return false }
        DispatchQueue.main.async { [weak editor] in
            guard let editor, editor.selectedID == topicID else { return }
            NotificationCenter.default.post(name: Notification.Name("AexusRevealTopic"), object: editor,
                                            userInfo: ["topicID": topicID, "center": true])
        }
        return true
    }
}
