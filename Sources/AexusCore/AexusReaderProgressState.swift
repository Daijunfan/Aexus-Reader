import Foundation

/// A value-only reading event. It never carries a stale copy of document metadata.
struct AexusReaderProgressSample: Sendable {
    let documentID: String
    let pageIndex: Int
    let recordedAt: Date
    let token: UUID
    let filePath: String?

    init(documentID: String, pageIndex: Int, filePath: String? = nil) {
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.recordedAt = Date()
        self.token = UUID()
        self.filePath = filePath
    }

    func applying(to document: AexusDocument) -> AexusDocument {
        guard document.id == documentID, filePath == nil || filePath == document.filePath else { return document }
        var updated = document
        let pageCount = max(1, document.pageCount)
        updated.currentPage = max(0, min(pageIndex, pageCount - 1))
        updated.readingProgress = Double(updated.currentPage + 1) / Double(pageCount)
        updated.lastOpenedAt = max(document.lastOpenedAt ?? recordedAt, recordedAt)
        return updated
    }
}

/// The database checks this gate after acquiring its transaction lock. Registration
/// never calls the database while holding this lock, so a late background batch
/// cannot overwrite a newer explicit navigation and there is no inverted lock order.
final class AexusReaderProgressCommitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var latestTokens: [String: UUID] = [:]

    func register(_ sample: AexusReaderProgressSample) {
        lock.lock()
        latestTokens[sample.documentID] = sample.token
        lock.unlock()
    }

    func isCurrent(_ sample: AexusReaderProgressSample) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return latestTokens[sample.documentID] == sample.token
    }

    func finish(_ sample: AexusReaderProgressSample) {
        lock.lock()
        defer { lock.unlock() }
        if latestTokens[sample.documentID] == sample.token {
            latestTokens.removeValue(forKey: sample.documentID)
        }
    }
}

/// Counters from the production progress path; inspecting them causes no UI publication.
public struct AexusReaderProgressDiagnostics: Equatable, Sendable {
    public let acceptedEvents: Int
    public let duplicateEvents: Int
    public let completedBatches: Int
    public let pendingDocuments: Int
}
