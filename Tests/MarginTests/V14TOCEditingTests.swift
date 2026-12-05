import Foundation
import CoreGraphics
import PDFKit
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// Static-authored V14 regressions. Only Manager executes this suite.
/// Database overloads avoid UI state, global undo history, and visible windows.
final class V14TOCEditingTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var document: MarginDocument!

    private struct Envelope: Decodable {
        let version: Int
        let items: [TOCItem]
    }

    private enum TransactionProbe: Error {
        case rollback
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-toc-editing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        document = MarginDocument(
            id: "v14-outline-document",
            title: "Outline fixture",
            filePath: directory.appendingPathComponent("source.pdf").path,
            format: .pdf,
            pageCount: 8
        )
        try database.upsertDocument(document)
    }

    override func tearDownWithError() throws {
        document = nil
        database = nil
        if let directory { try FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }

    func testRenameRetainsStableIdentitiesAndSurvivesReopeningDatabase() throws {
        let source = sourceTree()
        let edited = try apply(.rename(itemID: "a.2", title: "  Revised section \n"), source: source)

        XCTAssertEqual(try item("a.2", in: edited).title, "Revised section")
        XCTAssertEqual(flatten(edited).map(\.id), flatten(source).map(\.id))
        XCTAssertEqual(try item("a.2", in: edited).children.map(\.id), ["a.2.1"])
        XCTAssertEqual(try item("a.2", in: source).title, "Section A2", "Source values must remain immutable.")
        XCTAssertEqual(try persistedItems(), edited)

        let reopened = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        XCTAssertEqual(
            DocumentTOCEngine.resolveTOC(sourceItems: source, for: document, database: reopened),
            edited
        )
        XCTAssertEqual(
            MarginDocumentTOCResolver.resolve(sourceItems: source, for: document, database: reopened),
            edited,
            "Reader and Core consumers must agree on the persisted tree."
        )
    }

    func testInsertKeepsEqualPageOrderAndTargetsOnlyRequestedParent() throws {
        let source = sourceTree()
        let nested = try apply(.insert(title: "  New section  ", pageIndex: 1, parentID: "a"), source: source)
        let children = try item("a", in: nested).children
        XCTAssertEqual(children.map(\.title), ["Section A1", "New section", "Section A2"])
        let inserted = try XCTUnwrap(children.first(where: { $0.title == "New section" }))
        XCTAssertFalse(inserted.id.isEmpty)
        XCTAssertFalse(Set(flatten(source).map(\.id)).contains(inserted.id))
        XCTAssertEqual(inserted.level, 1)
        XCTAssertEqual(try item("b", in: nested), try item("b", in: source))

        let withRoot = try apply(.insert(title: "Front matter", pageIndex: 0, parentID: nil), source: source)
        XCTAssertEqual(withRoot.map(\.title), ["Part A", "Front matter", "Part B", "Part C"])
        XCTAssertEqual(try item("a", in: withRoot).children.map(\.id), children.map(\.id))
        XCTAssertEqual(Set(flatten(withRoot).map(\.id)).count, flatten(withRoot).count)
        XCTAssertEqual(try persistedItems(), withRoot)
    }

    func testIndentMovesWholeSubtreeUnderPreviousSibling() throws {
        let source = sourceTree()
        let edited = try apply(.indent(itemID: "b"), source: source)

        XCTAssertEqual(edited.map(\.id), ["a", "c"])
        XCTAssertEqual(try item("a", in: edited).children.map(\.id), ["a.1", "a.2", "b"])
        XCTAssertEqual(try item("b", in: edited).children.map(\.id), ["b.1"])
        XCTAssertEqual(try item("b", in: edited).level, 1)
        XCTAssertEqual(try item("b.1", in: edited).level, 2)
        XCTAssertEqual(Set(flatten(edited).map(\.id)), Set(flatten(source).map(\.id)))
        XCTAssertEqual(try persistedItems(), edited)
    }

    func testOutdentLeavesFollowingSiblingsWithTheirOriginalParent() throws {
        let source = sourceTree()
        let edited = try apply(.outdent(itemID: "a.1"), source: source)

        XCTAssertEqual(edited.map(\.id), ["a", "a.1", "b", "c"])
        XCTAssertEqual(try item("a", in: edited).children.map(\.id), ["a.2"])
        XCTAssertEqual(try item("a.2", in: edited).children.map(\.id), ["a.2.1"])
        XCTAssertEqual(try item("a.2", in: edited).level, 1)
        XCTAssertEqual(try item("a.2.1", in: edited).level, 2)
        XCTAssertEqual(try item("b", in: edited).children.map(\.id), ["b.1"])

        let movedAgain = try apply(.outdent(itemID: "a.2"), source: source)
        XCTAssertEqual(movedAgain.map(\.id), ["a", "a.2", "a.1", "b", "c"])
        XCTAssertTrue(try item("a", in: movedAgain).children.isEmpty)
        XCTAssertEqual(try item("a.2", in: movedAgain).children.map(\.id), ["a.2.1"])
        XCTAssertEqual(try item("a.2", in: movedAgain).level, 0)
        XCTAssertEqual(try item("a.2.1", in: movedAgain).level, 1)
    }

    func testDeleteRemovesExactlyTheSelectedSubtree() throws {
        let source = sourceTree()
        let edited = try apply(.delete(itemID: "a.2"), source: source)

        XCTAssertEqual(edited.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(try item("a", in: edited).children.map(\.id), ["a.1"])
        XCTAssertFalse(flatten(edited).contains(where: { $0.id == "a.2" || $0.id == "a.2.1" }))
        XCTAssertEqual(try item("b", in: edited), try item("b", in: source))
        XCTAssertEqual(try item("c", in: edited), try item("c", in: source))
        XCTAssertEqual(try persistedItems(), edited)
    }

    func testDeletingLastEntriesPersistsAnAuthoritativeEmptyOutline() throws {
        let source = [TOCItem(id: "native", title: "Native", pageIndex: 0)]
        let legacy = [TOCItem(id: "legacy", title: "Legacy", pageIndex: 2)]
        let legacyJSON = try saveLegacy(legacy)

        _ = try apply(.delete(itemID: "native"), source: source)
        let empty = try apply(.delete(itemID: "legacy"), source: source)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNotNil(database.getSetting(forKey: virtualKey))
        XCTAssertTrue(try persistedItems().isEmpty)
        XCTAssertTrue(DocumentTOCEngine.resolveTOC(sourceItems: source, for: document, database: database).isEmpty)
        XCTAssertTrue(MarginDocumentTOCResolver.resolve(sourceItems: source, for: document, database: database).isEmpty)
        XCTAssertEqual(database.getSetting(forKey: legacyKey), legacyJSON, "Legacy data is masked, not destroyed.")
    }

    func testResetRestoresNativeTreeAndCanIntentionallyResetToNoOutline() throws {
        let source = sourceTree()
        let legacyJSON = try saveLegacy([TOCItem(id: "legacy", title: "Old custom heading", pageIndex: 2)])
        _ = try apply(.rename(itemID: "a", title: "Virtual title"), source: source)

        let reset = try DocumentTOCEngine.resetTOC(for: document, nativeItems: source, database: database)
        XCTAssertEqual(reset, source)
        XCTAssertEqual(try persistedItems(), source)
        XCTAssertFalse(flatten(reset).contains(where: { $0.id == "legacy" }))

        let noNativeOutline = try DocumentTOCEngine.resetTOC(for: document, nativeItems: [], database: database)
        XCTAssertTrue(noNativeOutline.isEmpty)
        XCTAssertTrue(DocumentTOCEngine.resolveTOC(sourceItems: source, for: document, database: database).isEmpty)
        XCTAssertTrue(MarginDocumentTOCResolver.resolve(sourceItems: source, for: document, database: database).isEmpty)
        XCTAssertEqual(database.getSetting(forKey: legacyKey), legacyJSON)
    }

    func testLegacyFallbackSurvivesMalformedAndUnsupportedVirtualEnvelopes() throws {
        let source = [
            TOCItem(id: "source-first", title: "Source first", pageIndex: 0),
            TOCItem(id: "source-same-page", title: "Source tie", pageIndex: 2)
        ]
        _ = try saveLegacy([
            TOCItem(id: "legacy-same-page", title: "Legacy tie", pageIndex: 2),
            TOCItem(id: "legacy-last", title: "Legacy last", pageIndex: 6)
        ])
        let expectedIDs = ["source-first", "source-same-page", "legacy-same-page", "legacy-last"]

        XCTAssertEqual(
            DocumentTOCEngine.resolveTOC(sourceItems: source, for: document, database: database).map(\.id),
            expectedIDs
        )
        for invalid in ["not JSON", #"{"version":99,"items":[]}"#, #"{"version":1,"items":"invalid"}"#] {
            database.setSetting(invalid, forKey: virtualKey)
            let reader = DocumentTOCEngine.resolveTOC(sourceItems: source, for: document, database: database)
            XCTAssertEqual(reader.map(\.id), expectedIDs)
            XCTAssertEqual(reader, MarginDocumentTOCResolver.resolve(sourceItems: source, for: document, database: database))
        }
    }

    func testNonPDFEditsAndResetRejectWithoutChangingStoredSettings() throws {
        let source = [TOCItem(id: "source", title: "Source", pageIndex: 0)]
        for format in [DocumentFormat.epub, .markdown, .image] {
            var other = document!
            other.id = "not-pdf-\(format.rawValue)"
            other.format = format
            let key = DocumentTOCEngine.virtualTOCKey(for: other.id)
            let before = #"{"version":1,"items":[]}"#
            database.setSetting(before, forKey: key)
            let custom = [TOCItem(id: "custom", title: "Legacy custom", pageIndex: 1)]
            let customJSON = try XCTUnwrap(String(data: JSONEncoder().encode(custom), encoding: .utf8))
            database.setSetting(customJSON, forKey: "custom_toc.\(other.id)")

            XCTAssertThrowsError(try DocumentTOCEngine.applyTOCEdit(
                .rename(itemID: "source", title: "Changed"),
                to: other, sourceItems: source, database: database
            )) { error in
                guard case .some(.unsupportedDocumentFormat) = error as? DocumentTOCEditError else {
                    return XCTFail("Expected PDF-only edit guard, got \(error)")
                }
            }
            XCTAssertThrowsError(try DocumentTOCEngine.resetTOC(
                for: other, nativeItems: [], database: database
            )) { error in
                guard case .some(.unsupportedDocumentFormat) = error as? DocumentTOCEditError else {
                    return XCTFail("Expected PDF-only reset guard, got \(error)")
                }
            }
            XCTAssertEqual(database.getSetting(forKey: key), before)
            XCTAssertEqual(
                DocumentTOCEngine.resolveTOC(sourceItems: source, for: other, database: database).map(\.id),
                ["source", "custom"],
                "A PDF-only virtual override must not erase legacy headings of other formats."
            )
        }
    }

    func testRejectedEditsLeaveThePersistedTreeByteForByteUnchanged() throws {
        let source = sourceTree()
        _ = try apply(.rename(itemID: "a", title: "Baseline"), source: source)
        let before = try XCTUnwrap(database.getSetting(forKey: virtualKey))
        let rejected: [DocumentTOCEdit] = [
            .rename(itemID: "a", title: " \n "),
            .rename(itemID: "missing", title: "Missing"),
            .delete(itemID: "missing"),
            .indent(itemID: "a"),
            .outdent(itemID: "a"),
            .insert(title: " ", pageIndex: 0, parentID: nil),
            .insert(title: "Before page zero", pageIndex: -1, parentID: nil),
            .insert(title: "After final page", pageIndex: document.pageCount, parentID: nil),
            .insert(title: "Missing parent", pageIndex: 1, parentID: "missing")
        ]
        for edit in rejected {
            XCTAssertThrowsError(try apply(edit, source: source)) { error in
                XCTAssertTrue(error is DocumentTOCEditError)
            }
            XCTAssertEqual(database.getSetting(forKey: virtualKey), before)
        }
    }

    func testDuplicateOrEmptySourceIdentitiesCannotCreateAnOverride() throws {
        let invalidTrees: [[TOCItem]] = [
            [TOCItem(id: "", title: "Empty identity", pageIndex: 0)],
            [
                TOCItem(id: "duplicate", title: "Parent", pageIndex: 0, children: [
                    TOCItem(id: "duplicate", title: "Child", pageIndex: 1, level: 1)
                ])
            ]
        ]
        for tree in invalidTrees {
            XCTAssertThrowsError(try apply(
                .insert(title: "New heading", pageIndex: 1, parentID: nil), source: tree
            )) { error in
                guard case .some(.invalidHierarchy) = error as? DocumentTOCEditError else {
                    return XCTFail("Expected duplicate/empty identity rejection, got \(error)")
                }
            }
            XCTAssertNil(database.getSetting(forKey: virtualKey))
        }
    }

    func testOuterRollbackUndoesAnOtherwiseSuccessfulTOCEdit() throws {
        let source = sourceTree()
        _ = try apply(.rename(itemID: "a", title: "Baseline"), source: source)
        let before = try XCTUnwrap(database.getSetting(forKey: virtualKey))

        XCTAssertThrowsError(try database.inTransaction { () -> Void in
            _ = try apply(.rename(itemID: "a", title: "Must roll back"), source: source)
            XCTAssertNotEqual(database.getSetting(forKey: virtualKey), before)
            throw TransactionProbe.rollback
        }) { error in
            XCTAssertTrue(error is TransactionProbe)
        }
        XCTAssertEqual(database.getSetting(forKey: virtualKey), before)
        XCTAssertEqual(try item("a", in: DocumentTOCEngine.resolveTOC(
            sourceItems: source, for: document, database: database
        )).title, "Baseline")
    }

    func testCaughtNestedRollbackDoesNotPoisonTheOuterTransaction() throws {
        let source = sourceTree()
        _ = try apply(.rename(itemID: "a", title: "Baseline"), source: source)
        let before = try XCTUnwrap(database.getSetting(forKey: virtualKey))
        let markerKey = "v14.toc.transaction-marker"

        try database.inTransaction {
            database.setSetting("before", forKey: markerKey)
            do {
                try database.inTransaction { () -> Void in
                    _ = try DocumentTOCEngine.resetTOC(for: document, nativeItems: [], database: database)
                    XCTAssertTrue(try persistedItems().isEmpty)
                    throw TransactionProbe.rollback
                }
                XCTFail("The inner transaction should throw.")
            } catch TransactionProbe.rollback {
                XCTAssertEqual(database.getSetting(forKey: virtualKey), before)
            }
            database.setSetting("after", forKey: markerKey)
        }

        XCTAssertEqual(database.getSetting(forKey: virtualKey), before)
        XCTAssertEqual(database.getSetting(forKey: markerKey), "after")
    }

    func testNativeOutlineIDsStayStableAndAllVirtualOperationsPreservePDFBytes() throws {
        try createNativeOutlineFixture()
        let url = URL(fileURLWithPath: document.filePath)
        let bytesBefore = try Data(contentsOf: url)
        let source = DocumentTOCEngine.loadSourceTOC(for: document, includeHeuristicFallback: false)
        let secondRead = DocumentTOCEngine.loadSourceTOC(for: document, includeHeuristicFallback: false)
        XCTAssertEqual(source, secondRead)
        XCTAssertEqual(source.map(\.title), ["Native parent", "Native final"])
        let first = try XCTUnwrap(source.first)
        let last = try XCTUnwrap(source.last)
        XCTAssertEqual(first.children.map(\.title), ["Native child"])
        XCTAssertFalse(first.id.isEmpty)
        XCTAssertEqual(Set(flatten(source).map(\.id)).count, flatten(source).count)

        let edits: [DocumentTOCEdit] = [
            .rename(itemID: first.id, title: "Virtual parent"),
            .insert(title: "Virtual child", pageIndex: 2, parentID: first.id),
            .indent(itemID: last.id),
            .outdent(itemID: last.id),
            .delete(itemID: first.id)
        ]
        for edit in edits {
            let expected = try apply(edit, source: source)
            XCTAssertEqual(try Data(contentsOf: url), bytesBefore, "Virtual edits must not rewrite the PDF.")
            XCTAssertEqual(
                DocumentTOCEngine.loadTOC(for: document, database: database, includeHeuristicFallback: false),
                expected
            )
            XCTAssertEqual(
                MarginDocumentTOCResolver.resolve(sourceItems: source, for: document, database: database),
                expected
            )
        }
        _ = try DocumentTOCEngine.resetTOC(for: document, nativeItems: source, database: database)
        XCTAssertEqual(try Data(contentsOf: url), bytesBefore)
        XCTAssertEqual(
            DocumentTOCEngine.loadSourceTOC(for: document, includeHeuristicFallback: false),
            source,
            "Native embedded labels and stable identities must survive every virtual edit."
        )
    }

    @MainActor
    func testStaleLibraryOwnerRejectsEditAndResetWithoutCreatingAnOverride() async throws {
        let source = sourceTree()
        try await withIsolatedTOCStore { store in
            XCTAssertEqual(store.activeRoute, .library(section: .documents))
            // A delayed reader callback can still hold a document after its route changed.
            store.activeDocument = document
            XCTAssertNil(database.getSetting(forKey: virtualKey))
            assertStoreOwnerRejection(store, source: source, expectedRawValue: nil)
        }
    }

    @MainActor
    func testWrongStandaloneAndStudyOwnersPreserveExistingRawOverride() async throws {
        let source = sourceTree()
        _ = try apply(.rename(itemID: "a", title: "Preserved baseline"), source: source)
        let before = try XCTUnwrap(database.getSetting(forKey: virtualKey))
        let other = MarginDocument(
            id: "unrelated-document",
            title: "Unrelated document",
            filePath: directory.appendingPathComponent("unrelated.pdf").path,
            format: .pdf,
            pageCount: 8
        )
        try database.upsertDocument(other)
        let study = StudySet(
            id: "unrelated-study",
            title: "Unrelated study",
            documentIDs: [other.id],
            activeDocumentID: other.id
        )
        try database.upsertStudySet(study)

        try await withIsolatedTOCStore { store in
            store.openDocument(other)
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: other.id))
            assertStoreOwnerRejection(store, source: source, expectedRawValue: before)

            store.openStudySet(study)
            XCTAssertEqual(store.activeRoute, .studySet(studySetID: study.id))
            XCTAssertEqual(store.activeStudySet?.id, study.id)
            XCTAssertFalse(store.activeStudySet?.documentIDs.contains(document.id) ?? true)
            assertStoreOwnerRejection(store, source: source, expectedRawValue: before)
        }
    }

    @MainActor
    private func assertStoreOwnerRejection(
        _ store: MarginWorkspaceStore,
        source: [TOCItem],
        expectedRawValue: String?
    ) {
        let revision = store.contentMutationRevision
        XCTAssertThrowsError(try DocumentTOCEngine.applyTOCEdit(
            .rename(itemID: "a", title: "Must never be written"),
            to: document, sourceItems: source, store: store
        )) { error in
            guard case .some(.invalidReaderOwner) = error as? DocumentTOCEditError else {
                return XCTFail("Expected owner rejection before the write, got \(error)")
            }
        }
        XCTAssertEqual(database.getSetting(forKey: virtualKey), expectedRawValue)

        XCTAssertThrowsError(try DocumentTOCEngine.resetTOC(
            for: document, nativeItems: [], store: store
        )) { error in
            guard case .some(.invalidReaderOwner) = error as? DocumentTOCEditError else {
                return XCTFail("Expected reset owner rejection before the write, got \(error)")
            }
        }
        XCTAssertEqual(database.getSetting(forKey: virtualKey), expectedRawValue)
        XCTAssertEqual(store.contentMutationRevision, revision, "Rejected ownership must not publish a TOC mutation.")
    }

    @MainActor
    private func withIsolatedTOCStore(
        _ body: @MainActor (MarginWorkspaceStore) throws -> Void
    ) async throws {
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        var failure: Error?
        do { try body(store) } catch { failure = error }
        do { try await store.flushPendingReaderProgress() }
        catch { if failure == nil { failure = error } }
        do { try await store.flushPendingPreferences() }
        catch { if failure == nil { failure = error } }
        await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        if let failure { throw failure }
    }

    private var virtualKey: String { DocumentTOCEngine.virtualTOCKey(for: document.id) }
    private var legacyKey: String { "custom_toc.\(document.id)" }

    private func apply(_ edit: DocumentTOCEdit, source: [TOCItem]) throws -> [TOCItem] {
        try DocumentTOCEngine.applyTOCEdit(edit, to: document, sourceItems: source, database: database)
    }

    private func persistedItems() throws -> [TOCItem] {
        let raw = try XCTUnwrap(database.getSetting(forKey: virtualKey))
        let data = try XCTUnwrap(raw.data(using: .utf8))
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        XCTAssertEqual(envelope.version, 1)
        return envelope.items
    }

    @discardableResult
    private func saveLegacy(_ items: [TOCItem]) throws -> String {
        let value = try XCTUnwrap(String(data: JSONEncoder().encode(items), encoding: .utf8))
        database.setSetting(value, forKey: legacyKey)
        return value
    }

    private func flatten(_ items: [TOCItem]) -> [TOCItem] {
        items.flatMap { [$0] + flatten($0.children) }
    }

    private func item(_ id: String, in items: [TOCItem]) throws -> TOCItem {
        try XCTUnwrap(flatten(items).first(where: { $0.id == id }), "Missing TOC item \(id)")
    }

    private func sourceTree() -> [TOCItem] {
        [
            TOCItem(id: "a", title: "Part A", pageIndex: 0, children: [
                TOCItem(id: "a.1", title: "Section A1", pageIndex: 1, level: 1),
                TOCItem(id: "a.2", title: "Section A2", pageIndex: 3, level: 1, children: [
                    TOCItem(id: "a.2.1", title: "Detail A2", pageIndex: 3, level: 2)
                ])
            ]),
            TOCItem(id: "b", title: "Part B", pageIndex: 4, children: [
                TOCItem(id: "b.1", title: "Section B1", pageIndex: 5, level: 1)
            ]),
            TOCItem(id: "c", title: "Part C", pageIndex: 7)
        ]
    }

    /// Creates a real PDF only when Manager executes the test, without an NSApplication or window.
    private func createNativeOutlineFixture() throws {
        let baseURL = directory.appendingPathComponent("native-fixture-base.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = try XCTUnwrap(CGDataConsumer(url: baseURL as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for _ in 0..<document.pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 0.8, alpha: 1))
            context.fill(CGRect(x: 48, y: 760, width: 280, height: 2))
            context.endPDFPage()
        }
        context.closePDF()

        let pdf = try XCTUnwrap(PDFDocument(url: baseURL))
        let root = PDFOutline()
        let parent = PDFOutline()
        parent.label = "Native parent"
        parent.destination = PDFDestination(page: try XCTUnwrap(pdf.page(at: 0)), at: CGPoint(x: 0, y: 842))
        let child = PDFOutline()
        child.label = "Native child"
        child.destination = PDFDestination(page: try XCTUnwrap(pdf.page(at: 1)), at: CGPoint(x: 0, y: 842))
        parent.insertChild(child, at: 0)
        let lastChapter = PDFOutline()
        lastChapter.label = "Native final"
        lastChapter.destination = PDFDestination(page: try XCTUnwrap(pdf.page(at: 6)), at: CGPoint(x: 0, y: 842))
        root.insertChild(parent, at: 0)
        root.insertChild(lastChapter, at: 1)
        pdf.outlineRoot = root
        XCTAssertTrue(pdf.write(to: URL(fileURLWithPath: document.filePath)))
    }
}
