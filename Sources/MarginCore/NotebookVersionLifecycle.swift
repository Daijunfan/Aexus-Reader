import Foundation

public struct NotebookHistoryRequest: Identifiable {
    public let id = UUID()
    public let owner: NotebookVersionOwner
}

public extension ActiveWorkspaceRoute {
    var notebookVersionOwner: NotebookVersionOwner? {
        switch self {
        case .studySet(let id): return .init(kind: .study, id: id)
        case .documentReader(let id): return .init(kind: .document, id: id)
        case .reviewDeck, .library: return nil
        }
    }
}

public extension Notification.Name {
    static let marginFlushNotebookVersion = Notification.Name("com.aexus.marginreader.flushNotebookVersion")
    static let marginNotebookVersionRestored = Notification.Name("com.aexus.marginreader.notebookVersionRestored")
}

/// An editor can keep a live IME composition or a conflicting draft intact by
/// declining this synchronous, owner-scoped flush before version operations.
@MainActor
public final class NotebookVersionEditFlush: NSObject {
    public let owner: NotebookVersionOwner
    public let idle: Bool
    public private(set) var failure: String?
    init(owner: NotebookVersionOwner, idle: Bool) { self.owner = owner; self.idle = idle }
    public func decline(_ reason: String) { if failure == nil { failure = reason } }
}

@MainActor
final class NotebookVersionAutosave {
    private final class Session {
        let owner: NotebookVersionOwner
        var digest: Task<String?, Never>
        var idle: Task<Void, Never>?
        init(_ owner: NotebookVersionOwner, digest: Task<String?, Never>) { self.owner = owner; self.digest = digest }
    }

    private weak var store: MarginWorkspaceStore?
    private var current: Session?
    private var tail: Task<String?, Never>?
    var idleDelay: Duration = .seconds(30)

    init(_ store: MarginWorkspaceStore) { self.store = store }

    func synchronizeRoute() {
        let owner = store?.autoNotebookVersions == true ? store?.activeRoute.notebookVersionOwner : nil
        guard owner != current?.owner else { return }
        current?.idle?.cancel()
        if store?.autoNotebookVersions != true { current?.digest.cancel() }
        current = nil
        guard let owner, let database = store?.database else { return }
        let preceding = tail
        let baseline = Task.detached(priority: .utility) { () -> String? in
            _ = await preceding?.value
            return try? NotebookVersionStore(database: database).currentDigest(owner: owner)
        }
        current = Session(owner, digest: baseline)
        tail = baseline
    }

    func changed() {
        guard let session = current, store?.activeRoute.notebookVersionOwner == session.owner else { return }
        session.idle?.cancel()
        let delay = idleDelay
        session.idle = Task { @MainActor [weak self, weak session] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, let session, self.current === session, let store = self.store else { return }
            do { try store.flushNotebookVersionEditors(for: session.owner, idle: true) }
            catch { return } // A marked-text edit will schedule another capture after it changes.
            self.capture(session, reason: .idle)
        }
    }

    func leavingForHome() -> Bool {
        guard let session = current, let store, store.activeRoute.notebookVersionOwner == session.owner else { return true }
        do { try store.flushNotebookVersionEditors(for: session.owner) }
        catch { store.showToast(error.localizedDescription); return false }
        session.idle?.cancel()
        capture(session, reason: .leave)
        return true
    }

    private func capture(_ session: Session, reason: NotebookVersionReason) {
        guard let database = store?.database else { return }
        let previous = session.digest, preceding = tail, owner = session.owner
        let job = Task.detached(priority: .utility) { [weak store] () -> String? in
            _ = await preceding?.value
            let before = await previous.value
            guard !Task.isCancelled else { return before }
            do {
                let catalog = NotebookVersionStore(database: database)
                let now = try catalog.currentDigest(owner: owner)
                guard before != now else { return now }
                return try catalog.save(owner: owner, reason: reason, label: nil).digest
            } catch {
                await store?.showToast("自动版本保存失败：\(error.localizedDescription)")
                return before
            }
        }
        session.digest = job
        tail = job
    }

    func settled() async { _ = await tail?.value }

    func restored(_ owner: NotebookVersionOwner) {
        guard current?.owner == owner else { return }
        current?.idle?.cancel()
        current = nil
        synchronizeRoute()
    }
}

public extension MarginWorkspaceStore {
    func notebookVersionDraftChanged(for owner: NotebookVersionOwner) {
        if autoNotebookVersions, activeRoute.notebookVersionOwner == owner { versionAutosave.changed() }
    }

    func flushNotebookVersionEditors(for owner: NotebookVersionOwner, idle: Bool = false) throws {
        let request = NotebookVersionEditFlush(owner: owner, idle: idle)
        NotificationCenter.default.post(name: .marginFlushNotebookVersion, object: self, userInfo: ["request": request])
        if let message = request.failure { throw NSError(domain: "NotebookVersionEditor", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    func openNotebookHistory(for owner: NotebookVersionOwner) {
        do {
            try flushNotebookVersionEditors(for: owner)
            notebookHistory = NotebookHistoryRequest(owner: owner)
        } catch { showToast(error.localizedDescription) }
    }

    func notebookVersionDidRestore(_ owner: NotebookVersionOwner) {
        reloadAll()
        if autoNotebookVersions { versionAutosave.restored(owner) }
        NotificationCenter.default.post(name: .marginNotebookVersionRestored, object: self, userInfo: ["owner": owner])
    }
}
