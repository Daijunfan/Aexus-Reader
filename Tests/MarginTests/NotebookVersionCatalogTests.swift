import CoreGraphics
import Foundation
import XCTest
@testable import MarginCore

final class NotebookVersionCatalogTests: XCTestCase {
    private var folder: URL!
    private var db: MarginDatabase!
    private var doc: MarginDocument!
    private var study: StudySet!
    private var store: NotebookVersionStore { NotebookVersionStore(database: db) }
    private var owner: NotebookVersionOwner { .init(kind: .study, id: study.id) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Source.pdf")
        var box = CGRect(x: 0, y: 0, width: 280, height: 420)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.fill(box); context.endPDFPage(); context.closePDF()
        db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        doc = MarginDocument(title: "Source", filePath: file.path, format: .pdf, pageCount: 1)
        study = StudySet(title: "Study history", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
    }

    override func tearDownWithError() throws {
        db = nil
        try FileManager.default.removeItem(at: folder)
    }

    private func excerpt(_ text: String, scope: String? = nil) -> Excerpt {
        Excerpt(studySetID: scope ?? study.id, documentID: doc.id, pageIndex: 0, text: text)
    }

    func testDirectionalPreviewCASRestoreAndRecoverableDisplacedState() throws {
        var shared = excerpt("First text")
        let removed = excerpt("Restored record"), outside = excerpt("Standalone survives", scope: "")
        for value in [shared, removed, outside] { try db.upsertExcerpt(value) }
        let selected = try store.save(owner: owner, label: "Initial reading")
        XCTAssertEqual(try store.currentDigest(owner: owner), selected.digest)
        XCTAssertEqual(try store.save(owner: owner, reason: .idle).id, selected.id)
        XCTAssertEqual(try store.save(owner: owner, reason: .leave).id, selected.id)
        shared.text = "Edited in another session"
        try db.upsertExcerpt(shared)
        try db.deleteExcerpt(id: removed.id)
        let added = excerpt("Only in current state")
        try db.upsertExcerpt(added)
        let preview = try store.preview(id: selected.id)
        XCTAssertEqual(preview.records.added, 1)
        XCTAssertEqual(preview.records.modified, 1)
        XCTAssertEqual(preview.records.removed, 1)
        XCTAssertTrue(preview.changes.contains { $0.summary == "Restored record" && $0.direction == .added })
        XCTAssertTrue(preview.changes.contains { $0.summary == added.text && $0.direction == .removed })

        let external = try MarginDatabase(path: db.databasePath)
        shared.text = "Newest external edit"
        try external.upsertExcerpt(shared)
        XCTAssertThrowsError(try store.restore(id: selected.id, expectedCurrent: preview.currentDigest))
        XCTAssertEqual(try store.list(owner: owner).count, 1)
        let verified = try store.preview(id: selected.id)
        try store.restore(id: selected.id, expectedCurrent: verified.currentDigest)
        XCTAssertEqual(db.getExcerpt(id: shared.id)?.text, "First text")
        XCTAssertEqual(db.getExcerpt(id: removed.id)?.text, removed.text)
        XCTAssertNil(db.getExcerpt(id: added.id))
        XCTAssertEqual(db.getExcerpt(id: outside.id)?.text, outside.text)
        let backup = try XCTUnwrap(store.list(owner: owner).first)
        XCTAssertEqual(backup.reason, .beforeRestore)
        XCTAssertEqual(backup.digest, verified.currentDigest)
        try store.restore(id: selected.id, expectedCurrent: selected.digest)
        XCTAssertEqual(try store.list(owner: owner).count, 2)
        try store.restore(id: backup.id)
        XCTAssertEqual(db.getExcerpt(id: shared.id)?.text, shared.text)
        XCTAssertNotNil(db.getExcerpt(id: added.id))
        XCTAssertNil(db.getExcerpt(id: removed.id))
    }

    func testFileEditsDedupeScopedGCAndArchivesWithoutCatalogWrites() throws {
        let path = folder.appendingPathComponent("local-image.png")
        let firstBytes = Data(repeating: 0x4a, count: 65_536)
        try firstBytes.write(to: path)
        var a = excerpt("Study image"), b = excerpt("Independent image", scope: "")
        a.imagePath = path.path
        b.imagePath = path.path
        try db.upsertExcerpt(a); try db.upsertExcerpt(b)
        let documentOwner = NotebookVersionOwner(kind: .document, id: doc.id)
        let original = try store.save(owner: owner)
        let originalUsage = try store.usage(owner: owner)
        let duplicate = try store.save(owner: owner, label: "Manual checkpoint")
        let duplicateUsage = try store.usage(owner: owner)
        XCTAssertNotEqual(original.id, duplicate.id)
        XCTAssertEqual(duplicateUsage.versionCount, 2)
        XCTAssertEqual(duplicateUsage.objectCount, originalUsage.objectCount)
        XCTAssertEqual(duplicateUsage.physicalBytes, originalUsage.physicalBytes)
        XCTAssertEqual(duplicateUsage.logicalBytes, 2 * originalUsage.logicalBytes)
        let independent = try store.save(owner: documentOwner)
        let global = try store.usage()
        XCTAssertLessThan(try store.usage(owner: owner).reclaimableBytes, originalUsage.physicalBytes)
        XCTAssertLessThan(global.physicalBytes, originalUsage.physicalBytes + (try store.usage(owner: documentOwner)).physicalBytes)
        XCTAssertGreaterThan(global.sourceDocumentBytes, 0)
        XCTAssertGreaterThan(global.databaseBytes, 0)
        let portable = try store.snapshotArchive(owner: documentOwner)
        XCTAssertEqual(portable.index.versions.count, 1)
        XCTAssertEqual(try store.list(owner: documentOwner).map(\.id), [independent.id])
        let previous = try store.preview(id: original.id)
        let nextBytes = Data(repeating: 0x39, count: firstBytes.count)
        try nextBytes.write(to: path, options: .atomic)
        XCTAssertThrowsError(try store.restore(id: original.id, expectedCurrent: previous.currentDigest))
        let changed = try store.preview(id: original.id)
        XCTAssertEqual(changed.assets.modified, 1)
        try store.restore(id: original.id, expectedCurrent: changed.currentDigest)
        let asset = try XCTUnwrap(db.getExcerpt(id: a.id)?.imagePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: asset)), firstBytes)
        XCTAssertEqual(try Data(contentsOf: path), nextBytes)
        XCTAssertEqual(db.getExcerpt(id: b.id)?.imagePath, path.path)
        XCTAssertThrowsError(try store.remove(ids: [original.id,independent.id], owner: owner))
        try store.remove(ids: Set(try store.list(owner: owner).map(\.id)), owner: owner)
        XCTAssertTrue(try store.list(owner: owner).isEmpty)
        XCTAssertEqual(try store.list(owner: documentOwner).map(\.id), [independent.id])
        XCTAssertEqual(try store.exportArchive(owner: documentOwner).objects.values.contains(firstBytes), true)
        try store.remove(ids: [independent.id], owner: documentOwner)
        XCTAssertEqual(try store.usage().objectCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: asset))
    }

    func testPortableHistorySurvivesPurgeAndRejectsConflictsAtomically() throws {
        var item = excerpt("Authenticated history")
        try db.upsertExcerpt(item)
        let version = try store.save(owner: owner)
        let archive = try store.exportArchive(owner: owner)
        XCTAssertEqual(try archive.referencedDocumentIDs(), [doc.id])
        XCTAssertEqual(try archive.referencedDocuments(in: db)[doc.id]?.id, doc.id)
        let index = try NotebookVersionArchive.Index.decode(archive.index.encoded())
        let other = try MarginDatabase(path: folder.appendingPathComponent("mirror.sqlite").path)
        try other.upsertDocument(doc)
        let dst = NotebookVersionStore(database: other)
        let incoming = NotebookVersionArchive(index: index, objects: archive.objects)
        var invalid = archive.objects
        invalid[try XCTUnwrap(index.objectHashes.first)] = Data("invalid version blob".utf8)
        XCTAssertThrowsError(try dst.importArchive(.init(index: index, objects: invalid), expectedOwner: owner))
        XCTAssertTrue(try dst.list().isEmpty)
        XCTAssertThrowsError(try dst.importArchive(incoming, expectedOwner: .init(kind: .document, id: doc.id)))
        try dst.importArchive(incoming, expectedOwner: owner)
        try dst.importArchive(incoming, expectedOwner: owner)
        XCTAssertEqual(try dst.list(owner: owner).map(\.id), [version.id])
        let missing = try dst.preview(id: version.id)
        XCTAssertFalse(missing.ownerExists)
        try dst.restore(id: version.id, expectedCurrent: missing.currentDigest)
        XCTAssertEqual(other.getStudySet(id: study.id)?.title, study.title)
        XCTAssertEqual(other.getExcerpt(id: item.id)?.text, item.text)
        try db.deleteStudySetPermanently(id: study.id)
        XCTAssertEqual(try store.list(owner: owner).first?.title, study.title)
        try store.restore(id: version.id, expectedCurrent: store.currentDigest(owner: owner))
        XCTAssertEqual(db.getExcerpt(id: item.id)?.text, item.text)

        item.text = "Conflicting version identity"
        try db.upsertExcerpt(item)
        let otherVersion = try store.save(owner: owner)
        let expanded = try store.exportArchive(owner: owner)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: expanded.index.encoded()) as? [String:Any])
        let rows = try XCTUnwrap(document["versions"] as? [[String:Any]])
        var row = try XCTUnwrap(rows.first { ($0["info"] as? [String:Any])?["id"] as? String == otherVersion.id })
        var info = try XCTUnwrap(row["info"] as? [String:Any])
        info["id"] = version.id
        row["info"] = info
        document["versions"] = [row]
        let changedIndex = try NotebookVersionArchive.Index.decode(JSONSerialization.data(withJSONObject: document))
        let relevant = expanded.objects.filter { changedIndex.objectHashes.contains($0.key) }
        XCTAssertThrowsError(try dst.importArchive(.init(index: changedIndex, objects: relevant), expectedOwner: owner))
        XCTAssertEqual(try dst.list(owner: owner).map(\.digest), [version.digest])
    }

    func testFailedLiveRestoreRollsBackRecoveryEntryAndNewlyWrittenMedia() throws {
        var value = excerpt("With a saved file")
        let path = folder.appendingPathComponent("draft.jpg")
        try Data("original asset bytes".utf8).write(to: path)
        value.imagePath = path.path
        try db.upsertExcerpt(value)
        let version = try store.save(owner: owner)
        value.imagePath = nil
        value.text = "Retain if write fails"
        try db.upsertExcerpt(value)
        try db.executeRaw("""
            CREATE TRIGGER reject_version_restore BEFORE INSERT ON excerpts
            WHEN NEW.id='\(value.id)' BEGIN SELECT RAISE(ABORT,'restore test'); END;
            """)
        XCTAssertThrowsError(try store.restore(id: version.id))
        XCTAssertEqual(db.getExcerpt(id: value.id)?.text, value.text)
        XCTAssertEqual(try store.list(owner: owner).map(\.id), [version.id])
        let restored = db.mediaDirectoryURL.appendingPathComponent("RestoredNotebookMedia")
        XCTAssertTrue((try? FileManager.default.contentsOfDirectory(atPath: restored.path))?.isEmpty ?? true)
    }

    func testExplicitCompactionReclaimsDeletedBlobsWithoutTouchingOwnersOrLiveFiles() throws {
        let bytes = Data(repeating: 0x79, count: 3 * 1024 * 1024)
        let file = folder.appendingPathComponent("large-media.png")
        try bytes.write(to: file)
        var withMedia = excerpt("Live media")
        withMedia.imagePath = file.path
        try db.upsertExcerpt(withMedia)
        let disposable = try store.save(owner: owner)
        let retained = try store.save(owner: .init(kind: .document, id: doc.id))
        try store.remove(ids: [disposable.id], owner: owner)
        XCTAssertThrowsError(try db.inTransaction { try store.compactStorage() })
        func diskSize() -> Int64 {
            [db.databasePath, db.databasePath + "-wal"].reduce(0) { sum, path in
                sum + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0)
            }
        }
        let before = diskSize()
        let result = try store.compactStorage()
        XCTAssertEqual(result.beforeBytes, before)
        XCTAssertEqual(result.afterBytes, diskSize())
        XCTAssertEqual(result.reclaimedBytes, before - result.afterBytes)
        XCTAssertGreaterThan(result.reclaimedBytes, 1 << 20)
        XCTAssertEqual(try store.list().map(\.id), [retained.id])
        XCTAssertEqual(db.getExcerpt(id: withMedia.id)?.imagePath, file.path)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertNotNil(db.getStudySet(id: study.id))
    }

    func testMissingAddressedMediaCanBeRecoveredWhilePreservingNewerText() throws {
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9WBPk4sAAAAASUVORK5CYII="))
        let external = folder.appendingPathComponent("drawing.png")
        try bytes.write(to: external)
        var entry = excerpt("Original note")
        entry.imagePath = try PDFExtendedNote.importImage(at: external, into: db.mediaDirectoryURL)
        try db.upsertExcerpt(entry)
        let saved = try store.save(owner: owner)
        entry.commentText = "Typed after the saved version"
        try db.upsertExcerpt(entry)
        try FileManager.default.removeItem(atPath: XCTUnwrap(entry.imagePath))
        let preview = try store.preview(id: saved.id)
        XCTAssertEqual(preview.missingCurrentAssets.count, 1)
        XCTAssertTrue(preview.unrecoverableCurrentAssets.isEmpty)
        XCTAssertEqual(preview.assets.added, 1)
        XCTAssertThrowsError(try store.save(owner: owner))
        try store.restore(id: saved.id, expectedCurrent: preview.currentDigest)
        XCTAssertNil(db.getExcerpt(id: entry.id)?.commentText)
        let restored = try XCTUnwrap(db.getExcerpt(id: entry.id)?.imagePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restored)), bytes)
        let backup = try XCTUnwrap(store.list(owner: owner).first)
        XCTAssertEqual(backup.reason, .beforeRestore)
        try store.restore(id: backup.id)
        XCTAssertEqual(db.getExcerpt(id: entry.id)?.commentText, entry.commentText)

        var unknown = try XCTUnwrap(db.getExcerpt(id: entry.id))
        unknown.imagePath = folder.appendingPathComponent("never-recorded.png").path
        try db.upsertExcerpt(unknown)
        let unavailable = try store.preview(id: saved.id)
        XCTAssertEqual(unavailable.unrecoverableCurrentAssets.count, 1)
        let count = try store.list(owner: owner).count
        XCTAssertThrowsError(try store.restore(id: saved.id, expectedCurrent: unavailable.currentDigest))
        XCTAssertEqual(try store.list(owner: owner).count, count)
        XCTAssertEqual(db.getExcerpt(id: entry.id)?.imagePath, unknown.imagePath)
    }

    func testReattachedSourceLocationHasNoSemanticDiffAndPortableRestoreIsIdempotent() throws {
        let documentOwner = NotebookVersionOwner(kind: .document, id: doc.id)
        try db.upsertExcerpt(excerpt("Local text", scope: ""))
        let selected = try store.save(owner: documentOwner)
        let portable = try store.snapshotArchive(owner: documentOwner)
        let relocated = folder.appendingPathComponent("reattached.pdf")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: doc.filePath), to: relocated)
        doc.filePath = relocated.path
        try db.upsertDocument(doc)
        let preview = try store.preview(id: selected.id)
        XCTAssertTrue(preview.changes.isEmpty)
        XCTAssertNotEqual(preview.currentDigest, selected.digest)
        XCTAssertThrowsError(try store.restore(id: selected.id, expectedCurrent: selected.digest))
        try store.restore(id: selected.id, expectedCurrent: preview.currentDigest)
        try store.restoreSnapshotArchive(portable, expectedOwner: documentOwner)
        XCTAssertEqual(try store.save(owner: documentOwner, reason: .idle).id, selected.id)
        XCTAssertEqual(try store.list(owner: documentOwner).map(\.id), [selected.id])
        XCTAssertEqual(db.getDocument(id: doc.id)?.filePath, relocated.path)
    }

    func testTwoConnectionsCoalesceConcurrentAutomaticSaves() async throws {
        let other = NotebookVersionStore(database: try MarginDatabase(path: db.databasePath))
        let first = store, scope = owner
        async let a = first.save(owner: scope, reason: .idle)
        async let b = other.save(owner: scope, reason: .leave)
        let saved = try await [a,b]
        XCTAssertEqual(saved[0].id, saved[1].id)
        XCTAssertEqual(try first.list(owner: scope).map(\.id), [saved[0].id])
    }

    func testPhysicalSourceChangeAtSamePathInvalidatesAnAlreadyPresentedRestore() throws {
        var item = excerpt("Saved text")
        try db.upsertExcerpt(item)
        let version = try store.save(owner: owner)
        item.text = "Keep this edit if the source changed after preview"
        try db.upsertExcerpt(item)
        let previewed = try store.preview(id: version.id)
        let file = URL(fileURLWithPath: doc.filePath)
        var sourceBytes = try Data(contentsOf: file)
        sourceBytes.append(Data("\n% source edited externally\n".utf8))
        try sourceBytes.write(to: file, options: .atomic)
        XCTAssertNotEqual(try store.currentDigest(owner: owner), previewed.currentDigest)
        XCTAssertThrowsError(try store.restore(id: version.id, expectedCurrent: previewed.currentDigest))
        XCTAssertEqual(db.getExcerpt(id: item.id)?.text, item.text)
        XCTAssertEqual(try store.list(owner: owner).count, 1)
        try store.restore(id: version.id, expectedCurrent: store.currentDigest(owner: owner))
        XCTAssertEqual(db.getExcerpt(id: item.id)?.text, "Saved text")
        XCTAssertEqual(try Data(contentsOf: file), sourceBytes)
    }
}
