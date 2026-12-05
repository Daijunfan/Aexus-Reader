import CryptoKit
import Foundation
import MarginCore
import ReviewEngine
import XCTest
import XmindCore

final class NotebookVersionLibraryMergeTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!, source: MarginDatabase!, active: MarginDatabase!
    private var doc: MarginDocument!, study: StudySet!, archived: Excerpt!, node: MindMapNode!
    private var first: NotebookVersionInfo!, last: NotebookVersionInfo!, nativeID: UUID!, asset: Data!
    private var preparedRoot: URL!, output: URL!

    override func setUpWithError() throws {
        folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        source = try MarginDatabase(path: folder.appendingPathComponent("Source library/library.sqlite").path)
        active = try MarginDatabase(path: folder.appendingPathComponent("Active library/library.sqlite").path)
        let file = folder.appendingPathComponent("Readme.md")
        try Data("Previously mounted original".utf8).write(to: file)
        doc = MarginDocument(id: "original-document", title: "Working material", filePath: file.path, format: .markdown, pageCount: 1)
        study = StudySet(id: "original-study", title: "Original label", documentIDs: [doc.id])
        try source.upsertDocument(doc)
        try source.upsertStudySet(study)
        archived = Excerpt(id: "only-in-old-version", studySetID: study.id, documentID: doc.id, pageIndex: 0, text: doc.id)
        node = MindMapNode(id: "legacy-topic", studySetID: study.id, title: archived.id, bodyText: doc.id,
                           excerptID: archived.id, documentID: doc.id, pageIndex: 0)
        nativeID = StudyXmindMigration.topicID(node.id)
        archived.linkedNodeID = node.id
        asset = Data(repeating: 0x6d, count: 2 * 1024 * 1024)
        let image = source.mediaDirectoryURL.appendingPathComponent("image.bin")
        try asset.write(to: image)
        archived.imagePath = image.path
        try source.upsertExcerpt(archived)
        try source.upsertNode(node)
        var leaf = Topic(id: nativeID, title: node.title)
        leaf.notes = doc.id
        leaf.extras["aexus.margin.legacyNodeID"] = .string(node.id)
        leaf.extras["vendor-opaque-preserved"] = .string(archived.id)
        leaf.image = asset
        StudyXmindMigration.link(&leaf, to: [archived.id])
        var workbook = Workbook(sheets: [XmindCore.Sheet(title: "Historical worksheet", root: Topic(title: "Root", children: [leaf]))])
        workbook.resources["resources/" + archived.id + ".bin"] = asset
        _ = try source.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(workbook), expectedRevision: nil)
        let history = NotebookVersionStore(database: source), owner = NotebookVersionOwner(kind: .study, id: study.id)
        first = try history.save(owner: owner, label: archived.id)
        try source.deleteExcerpt(id: archived.id)
        last = try history.save(owner: owner, reason: .leave, label: doc.id)
        try source.deleteStudySetPermanently(id: study.id)
        XCTAssertEqual(try history.list(owner: owner).count, 2)
        output = folder.appendingPathComponent("Detached history.aexusbackup")
        _ = try MarginLibraryArchive.export(database: source, mode: .full, to: output)
        preparedRoot = active.managedDocumentsDirectory.appendingPathComponent("RestoredLibraries").appendingPathComponent(UUID().uuidString)
        let recovered = try MarginLibraryArchive.restoreNew(from: output, to: preparedRoot)
        try MarginWholeLibraryBackup.rebaseForActiveRestore(databaseAt: URL(fileURLWithPath: XCTUnwrap(recovered.libraryPath)),
                         from: preparedRoot, to: MarginWholeLibraryBackup.storageRoot(for: active))
    }

    override func tearDownWithError() throws {
        source = nil; active = nil
        try fm.removeItem(at: folder)
    }

    func testHistoryOnlyOwnerReusesBinaryObjectsAndRestoresTypedIDsWithoutChangingAuthoredStrings() throws {
        let identities = LibraryMergeIdentities()
        let root = MarginWholeLibraryBackup.storageRoot(for: active)
        let preparedFile = preparedRoot.appendingPathComponent("library.sqlite")
        let originalOwner = NotebookVersionOwner(kind: .study,id: study.id)
        let nextOwner = MarginLibraryMergeGraph.versionOwner(originalOwner, identities: identities)
        let mappedDoc = identities.id(doc.id, as: .document), mappedExcerpt = identities.id(archived.id, as: .excerpt)
        let mappedNode = identities.id(node.id, as: .node), mappedNative = try XCTUnwrap(UUID(uuidString: mappedNode))
        let binaryHash = SHA256.hash(data: asset).map { String(format: "%02x", $0) }.joined()
        try active.upsertDocument(doc)
        try active.upsertStudySet(study)
        var keep = archived!
        keep.text = "Existing live owner's independent record"
        try active.upsertExcerpt(keep)
        try fm.removeItem(atPath: doc.filePath)
        try fm.removeItem(atPath: archived.imagePath!)
        do {
            let prep = try MarginDatabase(path: preparedFile.path)
            let history = NotebookVersionStore(database: prep)
            XCTAssertThrowsError(try NotebookVersionStore(database: active).remapForLibraryMerge(identities: identities, activeRoot: root))
            try history.remapForLibraryMerge(identities: identities, activeRoot: root)
            let copied = try history.list(owner: nextOwner)
            XCTAssertEqual(copied.map(\.id), [identities.id(last.id, as: .version),identities.id(first.id, as: .version)])
            XCTAssertTrue(try history.list(owner: originalOwner).isEmpty)
            let old = try XCTUnwrap(copied.last)
            XCTAssertEqual(old.label, archived.id)
            XCTAssertEqual(old.title, first.title)
            XCTAssertEqual(old.createdAt.timeIntervalSince1970, first.createdAt.timeIntervalSince1970, accuracy: 0.00001)
            XCTAssertEqual(copied.first?.reason, .leave)
            XCTAssertNotEqual(old.digest, first.digest)
            let portable = try history.exportArchive(owner: nextOwner)
            XCTAssertEqual(try portable.referencedDocumentIDs(), [mappedDoc])
            XCTAssertEqual(portable.objects[binaryHash], asset)
            let oldEntry = try XCTUnwrap(portable.index.versions.first { $0.info.id == old.id })
            XCTAssertEqual(oldEntry.assets.values.filter { $0.hash == binaryHash }.count, 1)
            XCTAssertEqual(oldEntry.records.values.filter { $0 == binaryHash }.count, 2)
            try history.remapForLibraryMerge(identities: identities, activeRoot: root)
            XCTAssertEqual(try history.list(owner: nextOwner), copied)
            XCTAssertThrowsError(try history.remapForLibraryMerge(identities: LibraryMergeIdentities(), activeRoot: root))
        }
        try MarginLibraryMergeGraph.remap(databaseAt: preparedFile, identities: identities)
        try active.appendRemappedLibrary(from: preparedFile)
        let live = NotebookVersionStore(database: active)
        try live.restore(id: identities.id(first.id, as: .version))
        XCTAssertEqual(active.getStudySet(id: nextOwner.id)?.documentIDs, [mappedDoc])
        let resumed = try XCTUnwrap(active.getExcerpt(id: mappedExcerpt))
        XCTAssertEqual(resumed.text, doc.id)
        XCTAssertEqual(resumed.linkedNodeID, mappedNode)
        XCTAssertEqual(resumed.documentID, mappedDoc)
        XCTAssertEqual(resumed.studySetID, nextOwner.id)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(resumed.imagePath))), asset)
        let native = try StudyXmindMigration.openWorkbook(studyID: nextOwner.id, database: active).workbook
        let leaf = try XCTUnwrap(native.sheets[0].find(mappedNative))
        XCTAssertEqual(leaf.title, archived.id)
        XCTAssertEqual(leaf.notes, doc.id)
        XCTAssertEqual(leaf.extras["vendor-opaque-preserved"], .string(archived.id))
        XCTAssertEqual(leaf.image, asset)
        XCTAssertEqual(StudyXmindMigration.excerptIDs(for: leaf), [mappedExcerpt])
        XCTAssertEqual(native.resources["resources/" + archived.id + ".bin"], asset)
        XCTAssertEqual(active.getExcerpt(id: archived.id)?.text, keep.text)
    }

    func testVersionRewriteFailureLeavesOldCatalogAndObjectsIntact() throws {
        let ids = LibraryMergeIdentities(), prep = try MarginDatabase(path: preparedRoot.appendingPathComponent("library.sqlite").path)
        let history = NotebookVersionStore(database: prep)
        let before = try history.list(), usage = try history.usage()
        try prep.executeRaw("""
            CREATE TRIGGER reject_remapped_version BEFORE INSERT ON notebook_versions
            WHEN NEW.id='\(ids.id(last.id, as: .version))' BEGIN SELECT RAISE(ABORT,'controlled test'); END;
            """)
        XCTAssertThrowsError(try history.remapForLibraryMerge(identities: ids, activeRoot: MarginWholeLibraryBackup.storageRoot(for: active)))
        XCTAssertEqual(try history.list(), before)
        XCTAssertEqual(try history.usage().objectCount, usage.objectCount)
        XCTAssertNil(prep.getSetting(forKey: "library.backup.history-merge-namespace-v1"))
        try prep.executeRaw("DROP TRIGGER reject_remapped_version")
        try history.remapForLibraryMerge(identities: ids, activeRoot: MarginWholeLibraryBackup.storageRoot(for: active))
        XCTAssertEqual(try history.list().count, before.count)
    }
}
