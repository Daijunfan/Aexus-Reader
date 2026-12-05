import XCTest
import Foundation
import AppKit
import MarginCore
@testable import MarginUI

/// Pure dispatcher checks plus isolated real workspace/database transitions.
/// These do not send native events, create application windows, or validate
/// SwiftUI hit routing and native menu isolation. The callback-spy diagnostic
/// retains its narrower scope independently of the store-transition tests.
final class V12LibraryInteractionTests: XCTestCase {
    @MainActor
    func testBrowseActivationCallsOpenExactlyOnceWithoutSelecting() {
        let flags: [NSEvent.ModifierFlags] = [[], .capsLock, .option, [.capsLock, .option]]
        for modifierFlags in flags {
            assertDispatch(
                modifierFlags: modifierFlags,
                expectedAction: .open,
                expectedOpenCalls: 1,
                expectedSelections: []
            )
        }
    }

    @MainActor
    func testCommandTogglesSelectionWithoutOpeningInEveryShelfMode() {
        let flags: [NSEvent.ModifierFlags] = [.command, [.command, .option, .capsLock]]
        for batch in [false, true] {
            for trashed in [false, true] {
                for modifierFlags in flags {
                    assertDispatch(
                        isBatchMode: batch,
                        isTrashed: trashed,
                        modifierFlags: modifierFlags,
                        expectedAction: .toggleSelection,
                        expectedOpenCalls: 0,
                        expectedSelections: [.toggle]
                    )
                }
            }
        }
    }

    @MainActor
    func testShiftExtendsSelectionBeforeCommandBatchOrTrashRules() {
        let flags: [NSEvent.ModifierFlags] = [.shift, [.command, .shift], [.shift, .option, .capsLock]]
        for batch in [false, true] {
            for trashed in [false, true] {
                for modifierFlags in flags {
                    assertDispatch(
                        isBatchMode: batch,
                        isTrashed: trashed,
                        modifierFlags: modifierFlags,
                        expectedAction: modifierFlags.contains(.command) ? .extendSelectionAdditively : .extendSelection,
                        expectedOpenCalls: 0,
                        expectedSelections: [modifierFlags.contains(.command) ? .extendRangeAdditively : .extendRange]
                    )
                }
            }
        }
    }

    @MainActor
    func testExplicitBatchModeTogglesPrimarySelectionIncludingTrash() {
        for trashed in [false, true] {
            assertDispatch(
                isBatchMode: true,
                isTrashed: trashed,
                modifierFlags: [],
                expectedAction: .toggleSelection,
                expectedOpenCalls: 0,
                expectedSelections: [.toggle]
            )
        }
    }

    @MainActor
    func testTrashPrimaryActivationSelectsForRecoveryWithoutOpening() {
        assertDispatch(
            isTrashed: true,
            modifierFlags: [],
            expectedAction: .replaceSelection,
            expectedOpenCalls: 0,
            expectedSelections: [.replace]
        )
    }

    @MainActor
    func testControlContextClickDoesNotDispatchEitherCallback() {
        let flags: [NSEvent.ModifierFlags] = [
            .control,
            [.control, .command],
            [.control, .shift],
            [.control, .command, .shift, .option, .capsLock]
        ]
        for batch in [false, true] {
            for trashed in [false, true] {
                for modifierFlags in flags {
                    assertDispatch(
                        isBatchMode: batch,
                        isTrashed: trashed,
                        modifierFlags: modifierFlags,
                        expectedAction: .ignore,
                        expectedOpenCalls: 0,
                        expectedSelections: []
                    )
                }
            }
        }
    }

    @MainActor
    func testDiagnosticReportEncodesActualDispatcherResultsAndLimitedScope() throws {
        let report = try LibraryInteractionDiagnostics.run()
        XCTAssertTrue(report.passed)
        XCTAssertEqual(report.scope, "library.primaryAction.dispatcher.callbackSpies")
        XCTAssertFalse(report.checks.isEmpty)
        XCTAssertEqual(Set(report.checks.map(\.id)).count, report.checks.count)

        let requiredChecks: Set<String> = [
            "browse.primary", "browse.command", "browse.shift", "browse.command-shift",
            "batch.primary", "batch.shift",
            "trash.primary", "trash.command", "trash.shift",
            "context.control", "context.control-overrides-batch-shift",
            "context.control-overrides-trash-command",
            "browse.caps-lock", "browse.option", "browse.caps-lock-option", "browse.command-option"
        ]
        XCTAssertTrue(requiredChecks.isSubset(of: Set(report.checks.map(\.id))))
        for check in report.checks {
            XCTAssertTrue(check.passed, "\(check.id): \(check.actual)")
            XCTAssertFalse(check.expected.isEmpty)
            XCTAssertEqual(check.actual, check.expected, check.id)
        }
        XCTAssertEqual(
            Set(report.notVerified),
            [
                "AppKit/SwiftUI hit routing",
                "Nested menu isolation",
                "Workspace store transitions",
                "Visual rendering and theme alignment"
            ]
        )

        let encoded = try JSONEncoder().encode(report)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["passed", "scope", "checks", "notVerified"])
        let encodedChecks = try XCTUnwrap(object["checks"] as? [[String: Any]])
        XCTAssertEqual(encodedChecks.count, report.checks.count)
        for check in encodedChecks {
            XCTAssertEqual(Set(check.keys), ["id", "passed", "expected", "actual"])
        }

        let decoded = try JSONDecoder().decode(LibraryInteractionDiagnosticReport.self, from: encoded)
        XCTAssertEqual(decoded.passed, report.passed)
        XCTAssertEqual(decoded.scope, report.scope)
        XCTAssertEqual(decoded.notVerified, report.notVerified)
        XCTAssertEqual(decoded.checks.map(\.id), report.checks.map(\.id))
        XCTAssertEqual(decoded.checks.map(\.passed), report.checks.map(\.passed))
        XCTAssertEqual(decoded.checks.map(\.expected), report.checks.map(\.expected))
        XCTAssertEqual(decoded.checks.map(\.actual), report.checks.map(\.actual))
    }

    // MARK: - Isolated production workspace transitions

    @MainActor
    func testDocumentPrimaryActionOpensIndependentReaderWithoutCreatingOrReusingStudySet() async throws {
        for hasLinkedStudySet in [false, true] {
            try await withIsolatedWorkspace { store, database, directory in
                let document = try seedMarkdownDocument(store: store, database: database, directory: directory)
                if hasLinkedStudySet {
                    _ = store.createStudySet(
                        title: "Existing linked study", documentIDs: [document.id],
                        folderID: nil, openImmediately: false
                    )
                }
                let persistedStudySets = database.listStudySets(includeTrashed: true)
                let cachedStudyCount = store.studySets.count
                let persistedNodes = Dictionary(uniqueKeysWithValues: persistedStudySets.map {
                    ($0.id, database.listNodes(studySetID: $0.id))
                })
                XCTAssertEqual(store.activeRoute, .library(section: .documents))
                XCTAssertNil(store.activeStudySet)
                XCTAssertNil(store.activeDocument)

                var selections: [LibrarySelectionModifier] = []
                let action = LibraryPrimaryActionPolicy.perform(
                    isBatchMode: false,
                    isTrashed: false,
                    modifierFlags: [],
                    onSelect: { selections.append($0) },
                    onOpen: { store.openDocument(document) }
                )

                XCTAssertEqual(action, .open)
                XCTAssertTrue(selections.isEmpty)
                XCTAssertEqual(store.activeRoute, .documentReader(documentID: document.id))
                XCTAssertTrue(store.isDocumentReaderVisible)
                XCTAssertFalse(store.isMindMapVisible)
                XCTAssertNil(store.activeStudySet)
                XCTAssertEqual(store.activeDocument?.id, document.id)
                XCTAssertEqual(store.openReaderDocuments.map(\.id), [document.id])
                XCTAssertTrue(store.nodes.isEmpty, "A standalone reader must not load a linked study's canvas.")
                XCTAssertEqual(store.studySets.count, cachedStudyCount)
                XCTAssertEqual(database.listStudySets(includeTrashed: true), persistedStudySets)
                for (studyID, nodes) in persistedNodes {
                    XCTAssertEqual(database.listNodes(studySetID: studyID), nodes)
                }
                assertLibrarySelectionAndEditingAreClear(store)

                store.openLibrary(section: .documents)
                XCTAssertEqual(store.activeRoute, .library(section: .documents))
                XCTAssertTrue(store.isLibraryVisible)
                XCTAssertFalse(store.isMindMapVisible)
                XCTAssertNil(store.activeStudySet)
                XCTAssertNil(store.activeDocument)
                XCTAssertEqual(database.listStudySets(includeTrashed: true), persistedStudySets)
            }
        }
    }

    @MainActor
    func testStudyPrimaryActionOpensTheRequestedPersistedStudySet() async throws {
        try await withIsolatedWorkspace { store, database, directory in
            let document = try seedMarkdownDocument(store: store, database: database, directory: directory)
            let otherStudySet = store.createStudySet(
                title: "Other study set", documentIDs: [], folderID: nil, openImmediately: false
            )
            let target = store.createStudySet(
                title: "Requested study set", documentIDs: [document.id],
                folderID: nil, openImmediately: false
            )
            XCTAssertNil(store.activeStudySet)

            var selections: [LibrarySelectionModifier] = []
            let action = LibraryPrimaryActionPolicy.perform(
                isBatchMode: false,
                isTrashed: false,
                modifierFlags: [],
                onSelect: { selections.append($0) },
                onOpen: { store.openStudySet(target) }
            )

            XCTAssertEqual(action, .open)
            XCTAssertTrue(selections.isEmpty)
            XCTAssertEqual(store.activeRoute, .studySet(studySetID: target.id))
            XCTAssertTrue(store.isMindMapVisible)
            XCTAssertFalse(store.isDocumentReaderVisible)
            XCTAssertEqual(store.activeStudySet?.id, target.id)
            XCTAssertNotEqual(store.activeStudySet?.id, otherStudySet.id)
            XCTAssertEqual(store.activeDocument?.id, document.id)
            XCTAssertEqual(database.getStudySet(id: target.id)?.id, target.id)
            assertLibrarySelectionAndEditingAreClear(store)
        }
    }

    @MainActor
    func testReviewPrimaryActionOpensIndependentDeckWithoutChangingStudyLayout() async throws {
        try await withIsolatedWorkspace { store, database, directory in
            let document = try seedMarkdownDocument(store: store, database: database, directory: directory)
            let target = store.createStudySet(
                title: "Review target", documentIDs: [document.id],
                folderID: nil, openImmediately: false
            )
            store.openLibrary(section: .review)
            let originalStudySet = try XCTUnwrap(database.getStudySet(id: target.id))
            XCTAssertNotEqual(originalStudySet.viewMode, .reviewMode)
            XCTAssertEqual(store.activeRoute, .library(section: .review))
            XCTAssertNil(store.activeStudySet)

            var selections: [LibrarySelectionModifier] = []
            let action = LibraryPrimaryActionPolicy.perform(
                isBatchMode: false,
                isTrashed: false,
                modifierFlags: [],
                onSelect: { selections.append($0) },
                onOpen: { store.libraryStartReview(for: target, autoGenerateIfNeeded: true) }
            )

            XCTAssertEqual(action, .open)
            XCTAssertTrue(selections.isEmpty)
            let activeStudySet = try XCTUnwrap(store.activeStudySet)
            let persistedStudySet = try XCTUnwrap(database.getStudySet(id: target.id))
            XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: target.id))
            XCTAssertEqual(store.activeReviewDeckID, target.id)
            XCTAssertFalse(store.isMindMapVisible)
            XCTAssertFalse(store.isDocumentReaderVisible)
            XCTAssertEqual(activeStudySet.id, target.id)
            XCTAssertEqual(activeStudySet.viewMode, originalStudySet.viewMode)
            XCTAssertEqual(persistedStudySet.viewMode, originalStudySet.viewMode)
            XCTAssertEqual(persistedStudySet.splitOrientation, originalStudySet.splitOrientation)
            XCTAssertEqual(persistedStudySet.layoutStyle, originalStudySet.layoutStyle)
            XCTAssertEqual(store.activeDocument?.id, document.id)
            assertLibrarySelectionAndEditingAreClear(store)

            store.openLibrary(section: .review)
            XCTAssertEqual(store.activeRoute, .library(section: .review))
            XCTAssertNil(store.activeReviewDeckID)
            XCTAssertNil(store.activeStudySet)
            XCTAssertEqual(database.getStudySet(id: target.id)?.viewMode, originalStudySet.viewMode)
        }
    }

    @MainActor
    func testFolderPrimaryActionChangesActualSelectedFolderWithoutEditing() async throws {
        try await withIsolatedWorkspace { store, _, _ in
            let target = store.createFolder(name: "Destination")
            XCTAssertNil(store.selectedFolderID)

            var selections: [LibrarySelectionModifier] = []
            let action = LibraryPrimaryActionPolicy.perform(
                isBatchMode: false,
                isTrashed: false,
                modifierFlags: [],
                onSelect: { selections.append($0) },
                onOpen: { store.selectedFolderID = target.id }
            )

            XCTAssertEqual(action, .open)
            XCTAssertTrue(selections.isEmpty)
            XCTAssertEqual(store.selectedFolderID, target.id)
            XCTAssertTrue(store.folders.contains(where: { $0.id == target.id }))
            XCTAssertEqual(store.activeRoute, .library(section: .documents))
            XCTAssertNil(store.activeStudySet)
            assertLibrarySelectionAndEditingAreClear(store)
        }
    }

    @MainActor
    private func withIsolatedWorkspace(
        _ operation: @MainActor (MarginWorkspaceStore, MarginDatabase, URL) throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "aexus-v12-library-transition-\(UUID().uuidString)", isDirectory: true
        )
        let indexingScope = MarginDocumentIndexingScope(executionPolicy: .synchronous)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // This synchronous helper releases its store and Darwin observer
            // before the first suspension and before the fixture is removed.
            try exerciseIsolatedWorkspace(
                at: directory, indexingScope: indexingScope, operation: operation
            )
            await indexingScope.closeAndJoin(cancelPending: true)
            try FileManager.default.removeItem(at: directory)
        } catch {
            await indexingScope.closeAndJoin(cancelPending: true)
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    @MainActor
    private func exerciseIsolatedWorkspace(
        at directory: URL,
        indexingScope: MarginDocumentIndexingScope,
        operation: @MainActor (MarginWorkspaceStore, MarginDatabase, URL) throws -> Void
    ) throws {
        let database = try MarginDatabase(path: directory.appendingPathComponent("workspace.sqlite").path)
        let store = MarginWorkspaceStore(
            database: database,
            indexingScope: indexingScope,
            preferencePersistencePolicy: .synchronous
        )
        try operation(store, database, directory)
    }

    @MainActor
    private func seedMarkdownDocument(
        store: MarginWorkspaceStore,
        database: MarginDatabase,
        directory: URL
    ) throws -> MarginDocument {
        let fileURL = directory.appendingPathComponent("fixture.md")
        try "# Isolated library transition\n\nA local source document.\n".write(
            to: fileURL, atomically: true, encoding: .utf8
        )
        let document = MarginDocument(
            title: "Transition fixture", filePath: fileURL.path, format: .markdown
        )
        try database.upsertDocument(document)
        store.reloadAll()
        return document
    }

    @MainActor
    private func assertLibrarySelectionAndEditingAreClear(
        _ store: MarginWorkspaceStore,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(store.selectedDocumentIDs.isEmpty, file: file, line: line)
        XCTAssertTrue(store.selectedStudySetIDs.isEmpty, file: file, line: line)
        XCTAssertNil(store.editingNodeID, file: file, line: line)
    }

    @MainActor
    private func assertDispatch(
        isBatchMode: Bool = false,
        isTrashed: Bool = false,
        modifierFlags: NSEvent.ModifierFlags,
        expectedAction: LibraryPrimaryAction,
        expectedOpenCalls: Int,
        expectedSelections: [LibrarySelectionModifier],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var openCalls = 0
        var selections: [LibrarySelectionModifier] = []
        let action = LibraryPrimaryActionPolicy.perform(
            isBatchMode: isBatchMode,
            isTrashed: isTrashed,
            modifierFlags: modifierFlags,
            onSelect: { selections.append($0) },
            onOpen: { openCalls += 1 }
        )
        XCTAssertEqual(action, expectedAction, file: file, line: line)
        XCTAssertEqual(openCalls, expectedOpenCalls, file: file, line: line)
        XCTAssertEqual(selections, expectedSelections, file: file, line: line)
    }
}
