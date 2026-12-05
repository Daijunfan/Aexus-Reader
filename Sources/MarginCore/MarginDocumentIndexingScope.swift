import Foundation

/// Owns imports and PDF indexing for one disposable lifetime. Deferred indexing
/// remains the default; explicit synchronous indexing finishes within admission.
/// Share scopes across stores with the same lifetime and join before removing
/// their database files. Completion is not a claim that indexing succeeded.
public final class MarginDocumentIndexingScope: @unchecked Sendable {
    public enum ExecutionPolicy: Sendable {
        case deferred
        case synchronous
    }

    public let executionPolicy: ExecutionPolicy
    private typealias Worker = Task<Void, Never>

    private let lock = NSLock()
    private var isClosed = false
    private var cancelOnClose = false
    private var admissions = 0
    private var workers: [UUID: Worker] = [:]
    private var admissionWaiters: [CheckedContinuation<Void, Never>] = []

    public init(executionPolicy: ExecutionPolicy = .deferred) {
        self.executionPolicy = executionPolicy
    }

    /// Requests cancellation of currently registered deferred workers. This is
    /// not a barrier and does not cancel synchronous indexing or future work.
    public func cancelAll() {
        for worker in workerSnapshot() { worker.cancel() }
    }

    /// Permanently stops new admissions and waits for all admitted import and
    /// indexing I/O to end. Completion proves quiescence, not indexing success
    /// or full-document coverage; indexing failures remain reported by workers.
    public func closeAndJoin(cancelPending: Bool = true) async {
        for worker in closeAdmissions(cancelPending: cancelPending) {
            worker.cancel()
        }
        await withCheckedContinuation { continuation in
            waitForAdmissions(continuation)
        }
        // No admission can start or enqueue work after this snapshot.
        for worker in workerSnapshot() {
            await worker.value
        }
    }

    func beginAdmission() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { throw DocumentIndexingScopeError.closed }
        admissions += 1
    }

    func endAdmission() {
        let waiters: [CheckedContinuation<Void, Never>]
        lock.lock()
        admissions -= 1
        if admissions == 0 {
            waiters = admissionWaiters
            admissionWaiters.removeAll()
        } else {
            waiters = []
        }
        lock.unlock()
        for waiter in waiters { waiter.resume(returning: ()) }
    }

    /// Admission remains active through synchronous work or deferred registration.
    /// Already admitted imports may enqueue during close; deferred cancellation
    /// stays sticky, while synchronous work is joined by the admission barrier.
    func enqueuePDFIndexing(_ operation: @escaping @Sendable () -> Void) {
        if case .synchronous = executionPolicy {
            operation()
            return
        }
        let id = UUID()
        lock.lock()
        let worker: Worker = Task.detached(priority: .utility) {
            operation()
        }
        workers[id] = worker
        let shouldCancel = cancelOnClose
        lock.unlock()

        if shouldCancel { worker.cancel() }
        // Keep the scope alive for existing temporary-service callers. Remove a
        // worker only AFTER its actual Task.value completes, never from its defer.
        Task.detached(priority: .utility) { [self] in
            await worker.value
            removeCompletedWorker(id)
        }
    }

    private func closeAdmissions(cancelPending: Bool) -> [Worker] {
        lock.lock()
        isClosed = true
        cancelOnClose = cancelOnClose || cancelPending
        let toCancel = cancelOnClose ? Array(workers.values) : []
        lock.unlock()
        return toCancel
    }

    private func waitForAdmissions(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeImmediately: Bool
        lock.lock()
        if admissions == 0 {
            resumeImmediately = true
        } else {
            admissionWaiters.append(continuation)
            resumeImmediately = false
        }
        lock.unlock()
        if resumeImmediately { continuation.resume(returning: ()) }
    }

    private func workerSnapshot() -> [Worker] {
        lock.lock()
        defer { lock.unlock() }
        return Array(workers.values)
    }

    private func removeCompletedWorker(_ id: UUID) {
        lock.lock()
        let completed = workers.removeValue(forKey: id)
        lock.unlock()
        withExtendedLifetime(completed) {}
    }
}

private enum DocumentIndexingScopeError: LocalizedError, Sendable {
    case closed

    var errorDescription: String? {
        "文档导入工作域已关闭，不能继续导入"
    }
}
