import XCTest
import AppKit
@testable import MarginCore
@testable import MarginUI

final class V12ManagerIntegrationTests: XCTestCase {
    @MainActor
    func testBackgroundImportCompletionReportsOnlyItsBatchAfterPublication() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v12-import-completion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let db = try MarginDatabase(path: temporary.appendingPathComponent("test.sqlite").path)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        let first = temporary.appendingPathComponent("existing.txt")
        let second = temporary.appendingPathComponent("incoming.rtf")
        try "Already imported".write(to: first, atomically: true, encoding: .utf8)
        try "{\\rtf1\\ansi V12 asynchronous import completion}".write(to: second, atomically: true, encoding: .utf8)
        let existing = try XCTUnwrap(store.importDocuments(urls: [first]).first)
        let folder = store.createFolder(name: "Captured destination", parentID: nil)
        var completed: [MarginDocument] = []
        var didObservePublishedDocument = false
        await LibraryImportExportCoordinator.handleIncomingURLsInBackground(
            [second], store: store, targetFolderID: folder.id,
            onImported: { imported in
                completed = imported
                didObservePublishedDocument = imported.allSatisfy { document in
                    store.documents.contains { $0.id == document.id }
                }
            }
        )
        XCTAssertEqual(completed.count, 1)
        XCTAssertNotEqual(completed.first?.id, existing.id)
        XCTAssertEqual(completed.first?.folderID, folder.id)
        XCTAssertTrue(didObservePublishedDocument)
        XCTAssertEqual(completed.first?.sourceFileExtension, "rtf")
        XCTAssertNotNil(completed.first?.originalFilePath)
        XCTAssertNil(store.activeStudySet, "Importing into an association draft must not open a study automatically.")
        await store.documentIndexingScope.closeAndJoin(cancelPending: true)
    }
}
