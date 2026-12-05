import Foundation

public enum LibraryUtilitySection: String, Equatable, Sendable { case versions, backups }

public struct LibraryBackupOpenRequest: Identifiable, Sendable {
    public let id = UUID()
    public let url: URL
}

public extension MarginWorkspaceStore {
    /// Finder opens a package for inspection. Restoring requires a separate
    /// explicit action and a destination chosen by the user.
    func inspectLibraryBackup(at url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "aexusbackup" else { return }
        if !isLibraryVisible {
            do { if let owner = activeRoute.notebookVersionOwner { try flushNotebookVersionEditors(for: owner) } }
            catch { showToast(error.localizedDescription); return }
            openLibrary(section: .documents)
            guard isLibraryVisible else { return }
        }
        libraryUtilitySection = .backups
        libraryBackupOpenRequest = LibraryBackupOpenRequest(url: url.standardizedFileURL)
    }

    func consumeLibraryBackupOpenRequest(_ request: LibraryBackupOpenRequest) {
        if libraryBackupOpenRequest?.id == request.id { libraryBackupOpenRequest = nil }
    }
}
