import XCTest
import Foundation
import AppKit
import PDFKit
import CoreGraphics
@testable import MarginCore
@testable import MarginUI

final class V14LibraryInteractionTests: XCTestCase {
    @MainActor
    func testShiftRangeShrinksTowardItsOriginalAnchor() throws {
        let expanded = try XCTUnwrap(LibrarySelectionRange.resolve(
            orderedIDs: ["a", "b", "c", "d", "e"],
            selectedIDs: ["a"],
            anchorID: "a",
            targetID: "e",
            modifier: .extendRange
        ))
        XCTAssertEqual(expanded.selectedIDs, Set(["a", "b", "c", "d", "e"]))

        let shrunk = try XCTUnwrap(LibrarySelectionRange.resolve(
            orderedIDs: ["a", "b", "c", "d", "e"],
            selectedIDs: expanded.selectedIDs,
            anchorID: expanded.anchorID,
            targetID: "c",
            modifier: .extendRange
        ))
        XCTAssertEqual(shrunk.selectedIDs, Set(["a", "b", "c"]))
        XCTAssertEqual(shrunk.anchorID, "a")

        let reverse = try XCTUnwrap(LibrarySelectionRange.resolve(
            orderedIDs: ["a", "b", "c", "d", "e"],
            selectedIDs: ["a", "b", "c", "d", "e"],
            anchorID: "e",
            targetID: "d",
            modifier: .extendRange
        ))
        XCTAssertEqual(reverse.selectedIDs, Set(["d", "e"]))
        XCTAssertEqual(reverse.anchorID, "e")
    }

    @MainActor
    func testCommandShiftDispatchAddsRangeWithoutDroppingDisjointSelection() throws {
        var selection: LibrarySelectionRange.Result?
        let action = LibraryPrimaryActionPolicy.perform(
            isBatchMode: false,
            isTrashed: false,
            modifierFlags: [.command, .shift],
            onSelect: { modifier in
                selection = LibrarySelectionRange.resolve(
                    orderedIDs: ["a", "b", "c", "d", "e"],
                    selectedIDs: ["a", "e"],
                    anchorID: "a",
                    targetID: "c",
                    modifier: modifier
                )
            },
            onOpen: { XCTFail("Command+Shift must select, not open a document.") }
        )
        XCTAssertEqual(action, .extendSelectionAdditively)
        let result = try XCTUnwrap(selection)
        XCTAssertEqual(result.selectedIDs, Set(["a", "b", "c", "e"]))
        XCTAssertEqual(result.anchorID, "a")
    }

    @MainActor
    func testRangeDropsHiddenIDsAndUsesKeyboardFocusWhenAnchorIsStale() throws {
        let result = try XCTUnwrap(LibrarySelectionRange.resolve(
            orderedIDs: ["a", "b", "c", "d"],
            selectedIDs: ["a", "c", "hidden"],
            anchorID: "hidden",
            targetID: "d",
            modifier: .extendRange,
            fallbackAnchorID: "c"
        ))
        XCTAssertEqual(result.selectedIDs, Set(["c", "d"]))
        XCTAssertEqual(result.anchorID, "c")
        XCTAssertNil(LibrarySelectionRange.resolve(
            orderedIDs: ["a", "b"], selectedIDs: ["a"], anchorID: "a",
            targetID: "hidden", modifier: .extendRange
        ))
    }

    @MainActor
    func testDocumentCategoryBatchPreservesUntouchedMixedMembership() async throws {
        try await v14WithIsolatedLibrary { store, database, directory in
            let first = try v14SeedLibraryDocument(
                id: "v14-a", tags: ["keep", "mixed", "remove"], database: database, directory: directory
            )
            let second = try v14SeedLibraryDocument(
                id: "v14-b", tags: ["other", "remove"], database: database, directory: directory
            )
            try LibraryCategoryAssignmentWriter.apply(
                ["added": true, "remove": false],
                to: .batchDocuments([first.id, second.id]), store: store
            )
            XCTAssertEqual(Set(try XCTUnwrap(database.getDocument(id: first.id)).tags), Set(["keep", "mixed", "added"]))
            XCTAssertEqual(Set(try XCTUnwrap(database.getDocument(id: second.id)).tags), Set(["other", "added"]))

            try LibraryCategoryAssignmentWriter.apply(
                ["mixed": false], to: .batchDocuments([first.id, second.id]), store: store
            )
            XCTAssertEqual(Set(try XCTUnwrap(database.getDocument(id: first.id)).tags), Set(["keep", "added"]))
            XCTAssertEqual(Set(try XCTUnwrap(database.getDocument(id: second.id)).tags), Set(["other", "added"]))
        }
    }

    @MainActor
    func testSingleCategoryEditKeepsTagsAddedSinceTheSheetOpened() async throws {
        try await v14WithIsolatedLibrary { store, database, directory in
            let original = try v14SeedLibraryDocument(
                id: "v14-single", tags: ["keep", "remove"], database: database, directory: directory
            )
            var latest = original
            latest.tags.append("concurrent")
            try database.upsertDocument(latest)

            try LibraryCategoryAssignmentWriter.apply(
                ["added": true, "remove": false], to: .document(original), store: store
            )
            XCTAssertEqual(
                Set(try XCTUnwrap(database.getDocument(id: original.id)).tags),
                Set(["keep", "concurrent", "added"])
            )
        }
    }

    @MainActor
    func testDocumentCategoryBatchRollsBackOnAnActualSQLiteWriteFailure() async throws {
        try await v14WithIsolatedLibrary { store, database, directory in
            let first = try v14SeedLibraryDocument(
                id: "v14-a", tags: ["first"], database: database, directory: directory
            )
            let last = try v14SeedLibraryDocument(
                id: "v14-z", tags: ["last"], database: database, directory: directory
            )
            // Reject the second record on either upsert path, after the first record was writable.
            try database.executeRaw("""
                CREATE TRIGGER v14_reject_category_insert BEFORE INSERT ON documents
                WHEN NEW.id = 'v14-z'
                BEGIN SELECT RAISE(ABORT, 'v14 category write rejection'); END;
                CREATE TRIGGER v14_reject_category_update BEFORE UPDATE ON documents
                WHEN NEW.id = 'v14-z'
                BEGIN SELECT RAISE(ABORT, 'v14 category write rejection'); END;
                """)
            defer {
                try? database.executeRaw("""
                    DROP TRIGGER IF EXISTS v14_reject_category_insert;
                    DROP TRIGGER IF EXISTS v14_reject_category_update;
                    """)
            }

            XCTAssertThrowsError(try LibraryCategoryAssignmentWriter.apply(
                ["added": true], to: .batchDocuments([first.id, last.id]), store: store
            ))
            XCTAssertEqual(try XCTUnwrap(database.getDocument(id: first.id)).tags, ["first"])
            XCTAssertEqual(try XCTUnwrap(database.getDocument(id: last.id)).tags, ["last"])
        }
    }

    @MainActor
    func testStudySetCategoryBatchPreservesMixedTagsAndRejectsMissingTargetsAtomically() async throws {
        try await v14WithIsolatedLibrary { store, database, _ in
            var first = StudySet(title: "First", documentIDs: [])
            first.id = "v14-study-a"
            first.tags = ["mixed", "remove", "first"]
            var second = StudySet(title: "Second", documentIDs: [])
            second.id = "v14-study-b"
            second.tags = ["remove", "second"]
            try database.upsertStudySet(first)
            try database.upsertStudySet(second)

            try LibraryCategoryAssignmentWriter.apply(
                ["added": true, "remove": false],
                to: .batchStudySets([first.id, second.id]), store: store
            )
            XCTAssertEqual(Set(try XCTUnwrap(database.getStudySet(id: first.id)).tags), Set(["mixed", "first", "added"]))
            XCTAssertEqual(Set(try XCTUnwrap(database.getStudySet(id: second.id)).tags), Set(["second", "added"]))

            let before = try XCTUnwrap(database.getStudySet(id: first.id)).tags
            XCTAssertThrowsError(try LibraryCategoryAssignmentWriter.apply(
                ["must-rollback": true],
                to: .batchStudySets([first.id, "v14-study-z-missing"]), store: store
            ))
            XCTAssertEqual(try XCTUnwrap(database.getStudySet(id: first.id)).tags, before)
            XCTAssertNil(database.getStudySet(id: "v14-study-z-missing"))
        }
    }

    @MainActor
    func testNotebookCreationPersistsRequestedPagesFolderAndCategoriesWithoutNavigating() async throws {
        try await v14WithIsolatedLibrary { store, database, _ in
            let destination = CategoryFolder(name: "Notebook destination")
            try database.upsertFolder(destination)
            store.reloadAll()
            store.selectedTag = "Unrelated current category"
            let route = store.activeRoute
            let mode = store.workspaceMode
            let selectedFolder = store.selectedFolderID

            let result = try await LibraryBlankNotebookCreator.create(
                title: "  V14 Notebook  ", store: store, folderID: destination.id,
                tags: [" #Study ", "Study", "Other"], paper: .grid, pageCount: 3
            )
            XCTAssertTrue(result.warnings.isEmpty)
            let saved = try XCTUnwrap(database.getDocument(id: result.document.id))
            XCTAssertEqual(saved.title, "V14 Notebook")
            XCTAssertEqual(saved.format, .pdf)
            XCTAssertEqual(saved.pageCount, 3)
            XCTAssertEqual(saved.folderID, destination.id)
            XCTAssertEqual(Set(saved.tags), Set(["Study", "Other"]))
            XCTAssertEqual(store.activeRoute, route)
            XCTAssertEqual(store.workspaceMode, mode)
            XCTAssertEqual(store.selectedFolderID, selectedFolder)
            XCTAssertEqual(store.selectedTag, "Unrelated current category")

            let fileURL = URL(fileURLWithPath: saved.filePath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            XCTAssertTrue(fileURL.standardizedFileURL.path.hasPrefix(database.mediaDirectoryURL.standardizedFileURL.path + "/"))
            let pdf = try XCTUnwrap(PDFDocument(url: fileURL))
            XCTAssertEqual(pdf.pageCount, 3)
            XCTAssertNotNil(pdf.page(at: 2))
        }
    }

    @MainActor
    func testNotebookDefaultIsOneUnclassifiedPageDespiteCurrentCategory() async throws {
        try await v14WithIsolatedLibrary { store, database, _ in
            store.selectedTag = "Existing category"
            let result = try await LibraryBlankNotebookCreator.create(title: "Unclassified", store: store, tags: [])
            let saved = try XCTUnwrap(database.getDocument(id: result.document.id))
            XCTAssertTrue(saved.tags.isEmpty)
            XCTAssertEqual(saved.pageCount, 1)
            XCTAssertEqual(store.selectedTag, "Existing category")
            let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: saved.filePath)))
            XCTAssertEqual(pdf.pageCount, 1)
        }
    }

    @MainActor
    func testNotebookPaperStylesProduceDifferentActualVectorGeometryOnEveryPage() async throws {
        try await v14WithIsolatedLibrary { store, _, _ in
            for paper in [LibraryBlankNotebookPaper.blank, .ruled, .grid, .dotted] {
                let result = try await LibraryBlankNotebookCreator.create(
                    title: "Vector \(paper.rawValue)", store: store, paper: paper, pageCount: 2
                )
                XCTAssertTrue(result.warnings.isEmpty)
                let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: result.document.filePath)))
                XCTAssertEqual(pdf.pageCount, 2)
                for pageIndex in 0..<2 {
                    let page = try XCTUnwrap(pdf.page(at: pageIndex))
                    let content = try v14DecodedPDFPageContent(page)
                    let metrics = v14InspectVectorGeometry(content, bounds: page.bounds(for: .mediaBox))
                    let context = "\(paper.rawValue) page \(pageIndex + 1)"
                    XCTAssertGreaterThan(metrics.fillCount, 0, context)
                    switch paper {
                    case .blank:
                        XCTAssertEqual(metrics.horizontalLineCount, 0, context)
                        XCTAssertEqual(metrics.verticalLineCount, 0, context)
                        XCTAssertEqual(metrics.curveCount, 0, context)
                    case .ruled:
                        XCTAssertGreaterThan(metrics.horizontalLineCount, 2, context)
                        XCTAssertEqual(metrics.verticalLineCount, 0, context)
                        XCTAssertEqual(metrics.curveCount, 0, context)
                        XCTAssertGreaterThan(metrics.strokeCount, 0, context)
                    case .grid:
                        XCTAssertGreaterThan(metrics.horizontalLineCount, 2, context)
                        XCTAssertGreaterThan(metrics.verticalLineCount, 2, context)
                        XCTAssertEqual(metrics.curveCount, 0, context)
                        XCTAssertGreaterThan(metrics.strokeCount, 0, context)
                    case .dotted:
                        XCTAssertGreaterThan(metrics.curveCount, 12, context)
                        XCTAssertGreaterThan(metrics.fillCount, 1, context)
                    }
                }
            }
        }
    }

    @MainActor
    func testNotebookAcceptsTheDocumentedUpperPageCountBound() async throws {
        try await v14WithIsolatedLibrary { store, database, _ in
            XCTAssertEqual(LibraryBlankNotebookCreator.pageCountRange, 1...500)
            let result = try await LibraryBlankNotebookCreator.create(
                title: "Maximum blank pages", store: store, paper: .blank, pageCount: 500
            )
            XCTAssertTrue(result.warnings.isEmpty)
            XCTAssertEqual(try XCTUnwrap(database.getDocument(id: result.document.id)).pageCount, 500)
            let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: result.document.filePath)))
            XCTAssertEqual(pdf.pageCount, 500)
            XCTAssertNotNil(pdf.page(at: 499))
            XCTAssertNil(pdf.page(at: 500))
        }
    }

    @MainActor
    func testNotebookRejectsInvalidInputsBeforeRegisteringOrWritingPDFs() async throws {
        try await v14WithIsolatedLibrary { store, database, _ in
            let filesBefore = v14PDFPaths(in: database.mediaDirectoryURL)
            let idsBefore = Set(database.listDocuments(includeTrashed: true).map(\.id))
            for invalidCount in [-1, 0, 501, Int.max] {
                do {
                    _ = try await LibraryBlankNotebookCreator.create(
                        title: "Invalid pages", store: store, pageCount: invalidCount
                    )
                    XCTFail("Out-of-range pageCount \(invalidCount) must throw.")
                } catch {
                    XCTAssertFalse(error.localizedDescription.isEmpty)
                }
            }
            do {
                _ = try await LibraryBlankNotebookCreator.create(title: "   ", store: store)
                XCTFail("An empty title must throw.")
            } catch {
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
            do {
                _ = try await LibraryBlankNotebookCreator.create(
                    title: "Missing destination", store: store, folderID: "v14-folder-missing"
                )
                XCTFail("A missing destination must throw.")
            } catch {
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
            XCTAssertEqual(Set(database.listDocuments(includeTrashed: true).map(\.id)), idsBefore)
            XCTAssertEqual(v14PDFPaths(in: database.mediaDirectoryURL), filesBefore)
        }
    }
}

@MainActor
private func v14WithIsolatedLibrary(
    _ operation: @MainActor (MarginWorkspaceStore, MarginDatabase, URL) async throws -> Void
) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("aexus-v14-library-\(UUID().uuidString)", isDirectory: true)
    let scope = MarginDocumentIndexingScope(executionPolicy: .synchronous)
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await v14ExerciseLibrary(at: directory, scope: scope, operation: operation)
        await scope.closeAndJoin(cancelPending: true)
        try FileManager.default.removeItem(at: directory)
    } catch {
        await scope.closeAndJoin(cancelPending: true)
        try? FileManager.default.removeItem(at: directory)
        throw error
    }
}

@MainActor
private func v14ExerciseLibrary(
    at directory: URL,
    scope: MarginDocumentIndexingScope,
    operation: @MainActor (MarginWorkspaceStore, MarginDatabase, URL) async throws -> Void
) async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let database = try MarginDatabase(path: directory.appendingPathComponent("workspace.sqlite").path)
    // Production's default native/universal providers are installed by MarginProviders.
    // Keep the shared registry intact; exercise the actual creator and store path.
    let store = MarginWorkspaceStore(
        database: database, indexingScope: scope, preferencePersistencePolicy: .synchronous
    )
    do {
        try await operation(store, database, directory)
        try await store.flushPendingPreferences()
        try await store.flushPendingReaderProgress()
    } catch {
        try? await store.flushPendingPreferences()
        try? await store.flushPendingReaderProgress()
        throw error
    }
}

private func v14SeedLibraryDocument(
    id: String,
    tags: [String],
    database: MarginDatabase,
    directory: URL
) throws -> MarginDocument {
    let fileURL = directory.appendingPathComponent(id + ".md")
    try "# Library fixture\n\nActual isolated category data.\n".write(
        to: fileURL, atomically: true, encoding: .utf8
    )
    var document = MarginDocument(title: id, filePath: fileURL.path, format: .markdown)
    document.id = id
    document.tags = tags
    try database.upsertDocument(document)
    return document
}

private func v14PDFPaths(in directory: URL) -> Set<String> {
    guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
        return []
    }
    var paths: Set<String> = []
    for case let url as URL in enumerator where url.pathExtension.lowercased() == "pdf" {
        paths.insert(url.standardizedFileURL.path)
    }
    return paths
}

private enum V14LibraryFixtureError: Error {
    case missingPDFContents
    case missingPDFStream
}

private func v14DecodePDFStream(_ stream: CGPDFStreamRef) throws -> String {
    var format = CGPDFDataFormat.raw
    let bytes = try XCTUnwrap(CGPDFStreamCopyData(stream, &format))
    return try XCTUnwrap(String(data: bytes as Data, encoding: .isoLatin1))
}

private func v14DecodedPDFPageContent(_ page: PDFPage) throws -> String {
    let pageRef = try XCTUnwrap(page.pageRef)
    let dictionary = try XCTUnwrap(pageRef.dictionary)
    var stream: CGPDFStreamRef?
    if CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream {
        return try v14DecodePDFStream(stream)
    }
    var array: CGPDFArrayRef?
    guard CGPDFDictionaryGetArray(dictionary, "Contents", &array), let array else {
        throw V14LibraryFixtureError.missingPDFContents
    }
    var chunks: [String] = []
    for index in 0..<CGPDFArrayGetCount(array) {
        var item: CGPDFStreamRef?
        guard CGPDFArrayGetStream(array, index, &item), let item else {
            throw V14LibraryFixtureError.missingPDFStream
        }
        chunks.append(try v14DecodePDFStream(item))
    }
    return chunks.joined(separator: "\n")
}

private struct V14PDFVectorMetrics {
    var horizontalLineCount = 0
    var verticalLineCount = 0
    var curveCount = 0
    var strokeCount = 0
    var fillCount = 0
}

/// Inspect decoded PDF painting operators, independent of the creator's spacing and path loops.
/// Page-edge background rectangles are excluded from the interior line/curve topology.
private func v14InspectVectorGeometry(_ content: String, bounds: CGRect) -> V14PDFVectorMetrics {
    var metrics = V14PDFVectorMetrics()
    var operands: [Double] = []
    var currentPoint: CGPoint?
    func interior(_ point: CGPoint) -> Bool {
        point.x > bounds.minX + 1 && point.x < bounds.maxX - 1
            && point.y > bounds.minY + 1 && point.y < bounds.maxY - 1
    }
    for token in content.split(whereSeparator: { $0.isWhitespace }) {
        if let number = Double(String(token)) {
            operands.append(number)
            continue
        }
        let end: CGPoint? = operands.count >= 2
            ? CGPoint(x: CGFloat(operands[operands.count - 2]), y: CGFloat(operands[operands.count - 1]))
            : nil
        switch token {
        case "m":
            currentPoint = end
        case "l":
            if let start = currentPoint, let end, interior(start), interior(end) {
                let dx = abs(end.x - start.x)
                let dy = abs(end.y - start.y)
                if dy < 0.01 && dx > 1 { metrics.horizontalLineCount += 1 }
                if dx < 0.01 && dy > 1 { metrics.verticalLineCount += 1 }
            }
            currentPoint = end
        case "c", "v", "y":
            if let start = currentPoint, let end, interior(start), interior(end) {
                metrics.curveCount += 1
            }
            currentPoint = end
        case "S", "s":
            metrics.strokeCount += 1
            currentPoint = nil
        case "f", "f*", "F":
            metrics.fillCount += 1
            currentPoint = nil
        case "B", "B*", "b", "b*":
            metrics.strokeCount += 1
            metrics.fillCount += 1
            currentPoint = nil
        case "n":
            currentPoint = nil
        default:
            break
        }
        operands.removeAll(keepingCapacity: true)
    }
    return metrics
}
