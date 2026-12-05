import Foundation
import XCTest
import MarginCore
import ReviewEngine

/// OPKG carries a complete native study snapshot alongside an independently scoped
/// Anki collection. An empty Anki selection must not make callers discard that archive.
final class V14OPKGScopeTests: XCTestCase {
    private struct Fixture {
        let study: StudySet
        let document: MarginDocument
        let structuralRoot: MindMapNode
        let branchRoot: MindMapNode
        let branchChild: MindMapNode
        let outsideNode: MindMapNode
        let excerpt: Excerpt
        let cards: [Flashcard]

        var nodes: [MindMapNode] { [structuralRoot, branchRoot, branchChild, outsideNode] }
    }

    private struct VerifiedArchive {
        let report: ExportExecutionReport
        let manifest: OPKGManifest
        let bundle: MarginPackageBundle
        let anki: AnkiExportSummary
    }

    private func withDatabase(_ body: (MarginDatabase, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-opkg-scope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        try body(database, directory)
    }

    private func seed(database: MarginDatabase, directory: URL) throws -> Fixture {
        // Source-document bundling and media are not under test; no PDF renderer or
        // application store is needed to persist these independent native records.
        let document = MarginDocument(
            title: "Native document outside the Anki selection",
            filePath: directory.appendingPathComponent("reference.pdf").path,
            pageCount: 1
        )
        try database.upsertDocument(document)
        let study = StudySet(title: "OPKG scope fixture", documentIDs: [document.id])
        try database.upsertStudySet(study)
        let structuralRoot = MindMapNode(
            studySetID: study.id, title: "Empty structural root",
            bodyText: "核心知识框架根节点"
        )
        let branchRoot = MindMapNode(studySetID: study.id, title: "Branch with a card")
        let branchChild = MindMapNode(
            studySetID: study.id, parentID: branchRoot.id,
            title: "Inside branch", bodyText: "Inside branch answer"
        )
        var outsideNode = MindMapNode(
            studySetID: study.id, title: "Outside branch",
            bodyText: "Outside branch answer", documentID: document.id, pageIndex: 0
        )
        let excerpt = Excerpt(
            studySetID: study.id, documentID: document.id, pageIndex: 0,
            text: "Native excerpt retained outside the Anki selection",
            linkedNodeID: outsideNode.id
        )
        outsideNode.excerptID = excerpt.id
        for node in [structuralRoot, branchRoot, branchChild, outsideNode] {
            try database.upsertNode(node)
        }
        try database.upsertExcerpt(excerpt)
        let cards = [
            Flashcard(
                studySetID: study.id, sourceNodeID: branchChild.id,
                frontTitle: "Inside branch question", frontPrompt: "Recall inside",
                backContent: "Inside branch answer"
            ),
            Flashcard(
                studySetID: study.id, sourceNodeID: outsideNode.id,
                sourceExcerptID: excerpt.id, documentID: document.id, pageIndex: 0,
                frontTitle: "Outside branch question", frontPrompt: "Recall outside",
                backContent: "Outside branch answer"
            )
        ]
        for card in cards { try database.upsertFlashcard(card) }

        // A second study detects accidental widening of the native snapshot.
        let foreignStudy = StudySet(title: "Unrelated study must stay outside the archive")
        try database.upsertStudySet(foreignStudy)
        let foreignNode = MindMapNode(
            studySetID: foreignStudy.id, title: "Foreign node", bodyText: "Foreign answer"
        )
        try database.upsertNode(foreignNode)
        try database.upsertFlashcard(Flashcard(
            studySetID: foreignStudy.id, sourceNodeID: foreignNode.id,
            frontTitle: "Foreign question", frontPrompt: "Foreign prompt", backContent: "Foreign answer"
        ))
        return Fixture(
            study: study, document: document, structuralRoot: structuralRoot,
            branchRoot: branchRoot, branchChild: branchChild, outsideNode: outsideNode,
            excerpt: excerpt, cards: cards
        )
    }

    private func exportAndVerify(
        database: MarginDatabase, directory: URL, study: StudySet,
        name: String, options: ExportRequestOptions = .init(),
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> VerifiedArchive {
        let destination = directory.appendingPathComponent(name).appendingPathExtension("opkg")
        let report = try ExportCoordinator.exportOPKG(
            studySetID: study.id, destinationURL: destination, database: database, options: options
        )
        XCTAssertEqual(report.outputPath, destination.path, file: file, line: line)
        let raw = try Data(contentsOf: destination)
        XCTAssertGreaterThan(raw.count, 0, file: file, line: line)
        XCTAssertEqual(report.byteSize, Int64(raw.count), file: file, line: line)
        let manifest = try ExportCoordinator.verifyOPKG(at: destination)
        // Verify the embedded SQLite counts independently of the OPKG JSON manifest.
        let anki = try AnkiApkgExporter.verifyPackage(at: destination)
        XCTAssertEqual(manifest.ankiCardCount, anki.cardCount, file: file, line: line)
        let entries = try MarginZipArchive.unarchive(data: raw)
        let snapshot = try XCTUnwrap(entries["studyset.json"], file: file, line: line)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(MarginPackageBundle.self, from: snapshot)
        XCTAssertEqual(manifest.studySetID, study.id, file: file, line: line)
        XCTAssertEqual(bundle.studySet.id, study.id, file: file, line: line)
        return VerifiedArchive(report: report, manifest: manifest, bundle: bundle, anki: anki)
    }

    private func assertCompleteNativeSnapshot(
        _ archive: VerifiedArchive, fixture: Fixture,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(archive.manifest.nodeCount, 4, file: file, line: line)
        XCTAssertEqual(archive.manifest.excerptCount, 1, file: file, line: line)
        XCTAssertEqual(archive.manifest.flashcardCount, 2, file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            archive.report.itemCount, 7,
            "A zero-card Anki selection must still report the complete native archive.",
            file: file, line: line
        )
        XCTAssertEqual(Set(archive.bundle.nodes.map(\.id)), Set(fixture.nodes.map(\.id)), file: file, line: line)
        XCTAssertEqual(Set(archive.bundle.excerpts.map(\.id)), [fixture.excerpt.id], file: file, line: line)
        XCTAssertEqual(Set(archive.bundle.flashcards.map(\.id)), Set(fixture.cards.map(\.id)), file: file, line: line)
        XCTAssertEqual(Set(archive.bundle.documents.map(\.id)), [fixture.document.id], file: file, line: line)
        XCTAssertEqual(archive.bundle.studySet.title, fixture.study.title, file: file, line: line)
        XCTAssertEqual(archive.bundle.studySet.documentIDs, [fixture.document.id], file: file, line: line)
        XCTAssertEqual(archive.bundle.excerpts.first?.text, fixture.excerpt.text, file: file, line: line)
        XCTAssertEqual(
            archive.bundle.nodes.first { $0.id == fixture.branchChild.id }?.parentID,
            fixture.branchRoot.id, file: file, line: line
        )
        XCTAssertEqual(
            archive.bundle.flashcards.first { $0.sourceNodeID == fixture.outsideNode.id }?.backContent,
            "Outside branch answer", file: file, line: line
        )
    }

    func testStructuralRootWithNoAnkiCardsStillProducesCompleteNativeArchive() throws {
        try withDatabase { database, directory in
            let fixture = try seed(database: database, directory: directory)
            let full = try exportAndVerify(
                database: database, directory: directory, study: fixture.study, name: "unscoped"
            )
            XCTAssertEqual(full.anki.cardCount, 2, "The fixture has real Anki cards outside the structural scope.")
            let options = [
                ExportRequestOptions(rootNodeID: fixture.structuralRoot.id),
                ExportRequestOptions(ankiOptions: AnkiExportOptions(rootNodeID: fixture.structuralRoot.id))
            ]
            for (index, option) in options.enumerated() {
                let scoped = try exportAndVerify(
                    database: database, directory: directory, study: fixture.study,
                    name: "structural-\(index)", options: option
                )
                XCTAssertEqual(scoped.anki.cardCount, 0)
                XCTAssertEqual(scoped.anki.noteCount, 0)
                assertCompleteNativeSnapshot(scoped, fixture: fixture)
            }
        }
    }

    func testSelectingOnlyStructuralBranchRootDoesNotExportItsChildCardOrLoseNativeData() throws {
        try withDatabase { database, directory in
            let fixture = try seed(database: database, directory: directory)
            let selection: Set<String> = [fixture.branchRoot.id]
            let options = [
                ExportRequestOptions(selectedNodeIDs: selection),
                ExportRequestOptions(ankiOptions: AnkiExportOptions(selectedNodeIDs: selection))
            ]
            for (index, option) in options.enumerated() {
                let selected = try exportAndVerify(
                    database: database, directory: directory, study: fixture.study,
                    name: "selected-root-\(index)", options: option
                )
                XCTAssertEqual(selected.anki.cardCount, 0, "Explicit selection must not expand to descendant cards.")
                assertCompleteNativeSnapshot(selected, fixture: fixture)
            }
        }
    }

    func testTopLevelAndNestedBranchScopesAgreeWhileNativeSnapshotRemainsComplete() throws {
        try withDatabase { database, directory in
            let fixture = try seed(database: database, directory: directory)
            let options = [
                ExportRequestOptions(rootNodeID: fixture.branchRoot.id),
                ExportRequestOptions(ankiOptions: AnkiExportOptions(rootNodeID: fixture.branchRoot.id))
            ]
            for (index, option) in options.enumerated() {
                let branch = try exportAndVerify(
                    database: database, directory: directory, study: fixture.study,
                    name: "branch-\(index)", options: option
                )
                XCTAssertEqual(branch.anki.cardCount, 1, "The branch child is included and the unrelated card excluded.")
                XCTAssertEqual(branch.anki.noteCount, 1)
                assertCompleteNativeSnapshot(branch, fixture: fixture)
            }
            XCTAssertEqual(
                Set(database.listFlashcards(studySetID: fixture.study.id).map(\.id)),
                Set(fixture.cards.map(\.id)), "Export must not prune the source study."
            )
        }
    }

    func testGenuinelyEmptyStudyExportsItsNativeStudyRecordWithPositiveItemCount() throws {
        try withDatabase { database, directory in
            let study = StudySet(title: "Empty but valid native study", tags: ["Keep this study"])
            try database.upsertStudySet(study)
            let archive = try exportAndVerify(
                database: database, directory: directory, study: study, name: "empty-native-study"
            )
            XCTAssertEqual(archive.manifest.nodeCount, 0)
            XCTAssertEqual(archive.manifest.excerptCount, 0)
            XCTAssertEqual(archive.manifest.flashcardCount, 0)
            XCTAssertEqual(archive.anki.cardCount, 0)
            XCTAssertEqual(archive.anki.noteCount, 0)
            XCTAssertGreaterThanOrEqual(
                archive.report.itemCount, 1,
                "A valid native study record must not trigger the CLI's zero-item deletion path."
            )
            XCTAssertEqual(archive.bundle.studySet.title, study.title)
            XCTAssertEqual(archive.bundle.studySet.tags, study.tags)
            XCTAssertTrue(archive.bundle.nodes.isEmpty)
            XCTAssertTrue(archive.bundle.excerpts.isEmpty)
            XCTAssertTrue(archive.bundle.flashcards.isEmpty)
            XCTAssertTrue(archive.bundle.documents.isEmpty)
        }
    }
}
