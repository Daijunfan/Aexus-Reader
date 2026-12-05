import XCTest
import Foundation
import Dispatch
import Darwin
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import SQLite3
import XmindCore
@testable import MarginCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
@testable import MarginUI

/// V3 Full-Surface `aexus-margin` CLI End-to-End & Live IPC Suite (`M10` Exclusive)
/// - Exercises the real compiled `aexus-margin` binary via `Process` against isolated SQLite + Unix Socket.
/// - Zero mocks, zero foreground GUI windows (`AEXUS_HEADLESS_TEST=1`, `.prohibited`).
/// - Covers `library`/`doc`/`folder`, `study`/`studyset`, `excerpt` (text + offline Vision OCR + cloze + merge),
///   `mindmap`/`node` + `frame` + `link`, `outline` (bidirectional sync + indent/outdent/fold),
///   `review` (FSRS v5 4-grade scheduling + stats + heatmap), `export`/`import` (`.md`, `.apkg`, `.opml`, `.pdf`,
///   `.png`, `.svg`, `.marginpkg`, `.marginnotes`), live `ui` IPC round-trip, and `ui-snapshot` when routed.
final class V3FullCLISurfaceTests: XCTestCase {

    func testCLIMirrorUndoPreservesLaterIndependentSourceRowsAndComments() throws {
        let db = try MarginDatabase(path: dbPath)
        let file = tempDirURL.appendingPathComponent("Mirror history.pdf")
        try makeTestAcademicPDF(at: file, pageCount: 2)
        let original = MarginDocument(title: "Source", filePath: file.path, format: .pdf, pageCount: 2)
        try db.upsertDocument(original)
        let service = MarginVirtualPDFService(database: db)
        let occurrences = [VirtualPDFPage(documentID: original.id, pageIndex: 0), VirtualPDFPage(documentID: original.id, pageIndex: 1)]
        let target = try service.create(title: "Target", pages: occurrences)
        let source = Excerpt(studySetID: "", documentID: original.id, pageIndex: 0, text: "Edit only me")
        var independent = Excerpt(studySetID: "", documentID: original.id, pageIndex: 0, text: "Separate group")
        try db.upsertExcerpt(source)
        try db.upsertExcerpt(independent)
        let mapped = try db.registerVirtualExcerptPage(sourceDocumentID: original.id, sourcePageIndex: 0,
                                    destinationDocumentID: target.id, destinationPageIndex: 0, occurrenceID: occurrences[0].id, studySetID: "")
        let alias = try XCTUnwrap(mapped[source.id])
        let other = try XCTUnwrap(mapped[independent.id])
        try runCLI(["excerpt","color",alias,"--color","6"])
        try runCLI(["excerpt","comment",alias,"--text","Original CLI comment"])

        let writer = try MarginDatabase(path: dbPath)
        let later = Excerpt(studySetID: "", documentID: original.id, pageIndex: 0, text: "Created independently")
        try writer.upsertExcerpt(later)
        independent.commentText = "Later independent change"
        try writer.upsertExcerpt(independent)
        let copy = try XCTUnwrap(db.listDocumentExcerpts(documentID: target.id).first { $0.text == later.text }?.id)
        try runCLI(["undo","--offline"])
        XCTAssertNil(db.getExcerpt(id: source.id)?.commentText)
        try runCLI(["undo","--offline"])
        XCTAssertEqual(db.getExcerpt(id: source.id)?.colorIndex, source.colorIndex)
        XCTAssertEqual(db.getExcerpt(id: alias)?.colorIndex, source.colorIndex)
        try runCLI(["redo","--offline"])
        try runCLI(["redo","--offline"])
        for id in [later.id,copy] { XCTAssertEqual(db.getExcerpt(id: id)?.text, later.text) }
        for id in [independent.id,other] { XCTAssertEqual(db.getExcerpt(id: id)?.commentText, independent.commentText) }
        _ = try service.replacePages([occurrences[1],occurrences[0]], in: target)
        let history = db.getSetting(forKey: "cli.undo_stack_v1")
        let rejected = try runCLI(["undo","--offline"], expectSuccess: false)
        XCTAssertNotEqual(rejected.exitCode, 0)
        XCTAssertEqual(db.getSetting(forKey: "cli.undo_stack_v1"), history)
        XCTAssertEqual(db.getExcerpt(id: copy)?.pageIndex, 1)
        XCTAssertEqual(db.getExcerpt(id: alias)?.commentText, "Original CLI comment")
        XCTAssertEqual(db.getExcerpt(id: source.id)?.pageIndex, 0)
    }

    func testReorgInvalidZeroAndMalformedOrdersNeverMutateTheTarget() throws {
        let source = try runCLI(["doc","notebook","--title","Source","--pages","3","-q"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = try runCLI(["doc","reorg","create","--from",source,"--pages","2,1,2","-q"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let db = try MarginDatabase(path: dbPath)
        let previous = try XCTUnwrap(db.getDocument(id: target))
        let order = try XCTUnwrap(previous.virtualPDF?.pages)
        XCTAssertEqual(order.map(\.pageIndex), [1, 0, 1])
        XCTAssertEqual(Set(order.map(\.id)).count, 3)
        let selections: [[String: Any]] = [
            ["documentID":source, "firstPage":2, "lastPage":2, "kind":"contents"],
            ["documentID":source, "firstPage":0, "lastPage":1]
        ]
        let batch = String(decoding: try JSONSerialization.data(withJSONObject: selections), as: UTF8.self)
        let viaPipe = try runCLI(["doc","reorg","create","--stdin","-q"], stdinText: batch).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(db.getDocument(id: viaPipe)?.virtualPDF?.pages.map(\.pageIndex), [2,0,1])
        let bad = [
            ["append",target,"--from",source,"--pages","0"],
            ["append",target,"--from",source,"--pages","1,,2"],
            ["append",target,"--from",source,"--pge","0"],
            ["append",target,"--from",source,"--page","7"],
            ["append",target,"--from",source,"--pages","1","--page","0"],
            ["append",target,"--from",source,"--pages","1","--if-order","0"],
            ["reorder",target,"--order","2,2,1"],
            ["remove",target,"--pages","0"]
        ]
        for args in bad {
            _ = try runCLI(["doc","reorg"] + args + ["--json"], expectSuccess: false)
            let untouched = try XCTUnwrap(db.getDocument(id: target))
            XCTAssertEqual(untouched.virtualPDF?.pages, order)
            XCTAssertEqual(untouched.filePath, previous.filePath)
        }
        let note = try runCLI(["doc","note","add",source,"--page","1","--x","0","--y","0","-q"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try runCLI(["doc","note","update",source,note,"--page","0","-q"])
        let saved = try XCTUnwrap(db.pdfExtendedNote(id: note))
        XCTAssertEqual(saved.anchor, .init(x: 0, y: 0))
        XCTAssertEqual(saved.pageIndex, 0)
        _ = try runCLI(["doc","note","update",source,note,"--if-revision","0","--text","stale"], expectSuccess: false)
        XCTAssertEqual(try db.pdfExtendedNote(id: note)?.revision, saved.revision)
    }

    func testPDFAnnotationCLIHandlesAllKindsUnitsLayersAndTextboxInput() throws {
        let db = try MarginDatabase(path: dbPath)
        let file = tempDirURL.appendingPathComponent("Annotated.pdf")
        try makeTestAcademicPDF(at: file, pageCount: 2)
        var doc = MarginDocument(title: "Annotated", filePath: file.path, format: .pdf, pageCount: 2)
        var layers = ReaderInkLayerState()
        _ = try layers.apply(.createOrSelect("Corrections"))
        doc.inkLayers = layers
        try db.upsertDocument(doc)
        func add(_ kind: String, _ args: [String], stdin: String? = nil) throws -> PageAnnotation {
            let result = try runCLI(["doc","annotation","add",doc.id,"--page","1","--kind",kind,"--json"] + args, stdinText: stdin)
            let id = try XCTUnwrap(try parseJSONDict(result)["id"] as? String)
            return try XCTUnwrap(db.getAnnotation(id: id))
        }
        let ink = try add("inkPen", ["--points","0.1,0.2 0.4,0.55","--width","3.5","--opacity","0.7","--color","6"])
        XCTAssertTrue(ink.rect.isNormalized)
        XCTAssertEqual(ink.inkLayerID, layers.activeID)
        XCTAssertEqual(ink.lineWidth, 3.5)
        XCTAssertEqual(ink.opacity, 0.7)
        XCTAssertEqual(ink.points.count, 2)
        let high = try add("highlighterStroke", ["--points","45,70","--normalized","false","--layer","default"])
        XCTAssertFalse(high.rect.isNormalized)
        XCTAssertEqual(high.points, [.init(x: 45,y: 70)])
        XCTAssertEqual(high.effectiveInkLayerID, ReaderInkLayer.base.id)
        XCTAssertEqual(try add("rect", ["--rect","34,45,52,60"]).kind, .rect)
        XCTAssertEqual(try add("ellipse", ["--rect","0.1,0.2,0.3,0.4","--layer","Corrections"]).kind, .ellipse)
        XCTAssertEqual(try add("line", ["--points","200,120 40,120"]).points.first?.x, 200)
        XCTAssertEqual(try add("arrow", ["--rect","0.15,0.2,0.4,0.5"]).points.count, 2)
        let text = try add("textbox", ["--rect","22,44,164,56"], stdin: "First line\n第二行")
        XCTAssertEqual(text.textContent, "First line\n第二行")
        XCTAssertNil(text.inkLayerID)
        let filtered = try parseJSONArray(try runCLI(["doc","annotation","list",doc.id,"--page","1","--layer","shared","--json"]))
        XCTAssertEqual(filtered.compactMap { $0["id"] as? String }, [text.id])
        let originalBounds = try XCTUnwrap(PDFDocument(url: file)?.page(at: 1)?.bounds(for: .mediaBox))
        try runCLI(["doc","annotation","update",doc.id,ink.id,"--normalized","false"])
        let converted = try XCTUnwrap(db.getAnnotation(id: ink.id))
        XCTAssertFalse(converted.rect.isNormalized)
        XCTAssertEqual(converted.points[0].x, originalBounds.minX + 0.1 * originalBounds.width, accuracy: 0.0001)
        XCTAssertEqual(converted.points[0].y, originalBounds.minY + 0.2 * originalBounds.height, accuracy: 0.0001)
        let history = db.getSetting(forKey: "cli.undo_stack_v1")
        for flags in [["--width"], ["--opacity","2"], ["--points","outside"], ["--layer","missing layer"]] {
            let failed = try runCLI(["doc","annotation","update",doc.id,ink.id] + flags, expectSuccess: false)
            XCTAssertNotEqual(failed.exitCode, 0)
        }
        XCTAssertEqual(db.getSetting(forKey: "cli.undo_stack_v1"), history)
        XCTAssertEqual(db.getAnnotation(id: ink.id), converted)
        XCTAssertEqual(db.listDocumentAnnotations(documentID: doc.id).count, 7)
    }

    func testPDFAnnotationCLIUndoAndDeleteKeepCopiedAndSourceInkIndependent() throws {
        let db = try MarginDatabase(path: dbPath)
        let file = tempDirURL.appendingPathComponent("Source Ink.pdf")
        try makeTestAcademicPDF(at: file, pageCount: 1)
        let bytes = try Data(contentsOf: file)
        let doc = MarginDocument(title: "Source Ink", filePath: file.path, format: .pdf, pageCount: 1)
        let study = StudySet(title: "Copies", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
        let owned = ["--studyset",study.id,"--json"]
        let mark = try parseJSONDict(try runCLI(["doc","annotation","add",doc.id,"--page","0","--kind","inkPen",
                                                "--points","0.1,0.2 0.22,0.25","--color","2"] + owned))
        let sourceID = try XCTUnwrap(mark["id"] as? String)
        let result = try parseJSONDict(try runCLI(["doc","reorg","create","--from",doc.id,"--kind","selection","--pages","1",
                                                  "--rect","0.05,0.1,0.4,0.4","--title","Selected Ink"] + owned))
        let target = try XCTUnwrap(extractEntityID(from: result))
        let copy = try XCTUnwrap(db.listAnnotations(studySetID: study.id, documentID: target).first)
        XCTAssertNotEqual(copy.id, sourceID)
        try runCLI(["doc","annotation","update",target,copy.id,"--color","8","--width","4"] + owned)
        var external = try XCTUnwrap(db.getAnnotation(id: sourceID))
        external.opacity = 0.25
        try db.upsertAnnotation(external)
        try runCLI(["undo","--offline"])
        XCTAssertEqual(db.getAnnotation(id: copy.id), copy)
        XCTAssertEqual(db.getAnnotation(id: sourceID), external)
        try runCLI(["redo","--offline"])
        XCTAssertEqual(db.getAnnotation(id: copy.id)?.colorIndex, 8)
        XCTAssertNotEqual(try runCLI(["doc","annotation","remove",doc.id,copy.id] + owned, expectSuccess: false).exitCode, 0)
        XCTAssertNotEqual(try runCLI(["doc","annotation","get",target,copy.id], expectSuccess: false).exitCode, 0)
        try runCLI(["doc","annotation","remove",target,copy.id] + owned)
        XCTAssertNil(db.getAnnotation(id: copy.id))
        try runCLI(["undo","--offline"])
        var changed = try XCTUnwrap(db.getAnnotation(id: copy.id))
        changed.opacity = 0.42
        try db.upsertAnnotation(changed)
        let redo = db.getSetting(forKey: "cli.redo_stack_v1")
        XCTAssertNotEqual(try runCLI(["redo","--offline"], expectSuccess: false).exitCode, 0)
        XCTAssertEqual(db.getSetting(forKey: "cli.redo_stack_v1"), redo)
        XCTAssertEqual(db.getAnnotation(id: copy.id), changed)
        XCTAssertEqual(db.getAnnotation(id: sourceID), external)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    private var tempDirURL: URL!
    private var dbPath: String!
    private var sockPath: String!
    private var cliBinaryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aexus_v3_m10_cli_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.tempDirURL = base
        self.dbPath = base.appendingPathComponent("v3_cli_e2e.sqlite").path
        self.sockPath = "/tmp/m10_v3_\(UInt32.random(in: 100_000...999_999)).sock"
        self.cliBinaryURL = try Self.resolveOrBuildCLIBinary()
    }

    override func tearDownWithError() throws {
        if let sockPath {
            unlink(sockPath)
        }
        if let tempDirURL {
            try? FileManager.default.removeItem(at: tempDirURL)
        }
        try super.tearDownWithError()
    }

    func testResolvedBundleBinaryHonorsCommandAndHeadlessScopes() async throws {
        let resolved = cliBinaryURL.resolvingSymlinksInPath()
        let executable = resolved.lastPathComponent == "AexusMarginReader" ? resolved
            : resolved.deletingLastPathComponent().appendingPathComponent("AexusMarginReader")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))
        let unusedDB = tempDirURL.appendingPathComponent("unused.sqlite").path
        let unusedSocket = sockPath + ".unused"
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "AEXUS_MARGIN_CLI")
        environment["AEXUS_HEADLESS_TEST"] = "1"
        environment["AEXUS_MARGIN_DB"] = unusedDB
        environment["AEXUS_MARGIN_SOCK"] = unusedSocket
        defer { unlink(unusedSocket) }

        let created = try Self.runProcess(executable: executable,
            arguments: ["--db", dbPath, "--sock", sockPath, "study", "create", "--title", "Explicit scope", "--quiet"],
            environment: environment, timeout: 8)
        XCTAssertEqual(created.exitCode, 0, created.stderr)
        XCTAssertNotNil(UUID(uuidString: created.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
        let result = try Self.runProcess(executable: executable, arguments: ["--cli", "--db", dbPath, "study", "list"],
                                         environment: environment, timeout: 8)
        XCTAssertEqual(result.exitCode, 0, result.stderr)
        XCTAssertTrue(result.stdout.contains("Explicit scope"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unusedDB))

        let host = Process()
        host.executableURL = executable
        host.arguments = ["--headless", "--db", dbPath, "--sock", sockPath]
        host.environment = environment
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        let terminated = expectation(description: "Background host exited")
        host.terminationHandler = { _ in terminated.fulfill() }
        try host.run()
        defer { if host.isRunning { host.terminate() } }
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: sockPath), host.isRunning, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sockPath))
        let status = MarginIPCClient.send(IPCRequest(action: .status), socketPath: sockPath, timeoutMs: 1500)
        XCTAssertEqual(status?.ok, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unusedDB))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unusedSocket))
        if host.isRunning { host.terminate() }
        await fulfillment(of: [terminated], timeout: 4)
        if host.isRunning {
            var status: Int32 = 0
            if waitpid(host.processIdentifier, &status, WNOHANG) == 0 { _ = Darwin.kill(host.processIdentifier, SIGKILL) }
        }
    }

    private func nativeUndoFixture() throws -> (db: MarginDatabase, study: StudySet, topic: Topic) {
        let db = try MarginDatabase(path: dbPath)
        let study = StudySet(title: "Native history")
        try db.upsertStudySet(study)
        let topic = Topic(title: "Original topic")
        var book = Workbook(sheets: [XmindCore.Sheet(title: "Study", root: Topic(title: "Root", children: [topic]))])
        book.resources["resources/history.png"] = Data([12, 31, 42])
        _ = try db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(book), expectedRevision: nil)
        return (db, study, topic)
    }

    func testOfflineExcerptDeletionKeepsPaperAndUndoRestoresItsExactNativeLink() throws {
        let db = try MarginDatabase(path: dbPath)
        let pdf = tempDirURL.appendingPathComponent("Source.pdf")
        try makeTestAcademicPDF(at: pdf, pageCount: 1)
        let doc = MarginDocument(title: "Source", filePath: pdf.path, format: .pdf, pageCount: 1)
        let study = StudySet(title: "Paper links", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
        _ = try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
        for owner in ["", study.id] {
            let source = Excerpt(studySetID: owner, documentID: doc.id, pageIndex: 0, text: "Captured material",
                                 rects: [.init(x: 0.2, y: 0.5, width: 0.4, height: 0.1, isNormalized: true)])
            let node = owner.isEmpty ? nil : MindMapNode(studySetID: owner, title: source.text, excerptID: source.id)
            let captured = try db.capturePDFSelection(source, node: node, mode: .margin, anchor: .init(x: 0.4, y: 0.6))
            let mapBefore = try db.studyMindMap(id: study.id)
            let flags = owner.isEmpty ? [] : ["--studyset", owner]
            try runCLI(["excerpt", "delete", source.id] + flags)
            XCTAssertNil(try db.pdfExtendedNote(id: captured.note.id)?.sourceExcerptID)
            let independent = Excerpt(studySetID: owner, documentID: doc.id, pageIndex: 0, text: "Another capture")
            try db.upsertExcerpt(independent)
            let otherPaper = try db.extendPDFExcerpt(independent, anchor: .init(x: 0.8, y: 0.9)).note
            try runCLI(["undo", "--offline"])
            XCTAssertEqual(db.getExcerpt(id: source.id)?.text, source.text)
            XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: source.id)?.id, captured.note.id)
            XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: independent.id)?.id, otherPaper.id)
            XCTAssertEqual(try db.studyMindMap(id: study.id)?.payload, mapBefore?.payload)
            try runCLI(["redo", "--offline"])
            XCTAssertNil(db.getExcerpt(id: source.id))
            XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: independent.id)?.id, otherPaper.id)
            var concurrent = try XCTUnwrap(db.pdfExtendedNote(id: captured.note.id))
            concurrent.mode = .collapsed
            let updated = try db.savePDFExtendedNote(concurrent)
            let beforeFailure = db.getSetting(forKey: "cli.undo_stack_v1")
            let rejected = try runCLI(["undo", "--offline"], expectSuccess: false)
            XCTAssertNotEqual(rejected.exitCode, 0)
            XCTAssertEqual(db.getSetting(forKey: "cli.undo_stack_v1"), beforeFailure)
            XCTAssertNil(db.getExcerpt(id: source.id))
            XCTAssertEqual(try db.pdfExtendedNote(id: updated.id)?.mode, .collapsed)
        }
    }

    func testNativeWorkbookOfflineUndoRedoIsAtomicAndKeepsAdjacentHistory() throws {
        let (db, study, topic) = try nativeUndoFixture()
        let initial = try XCTUnwrap(db.studyMindMap(id: study.id))
        try runCLI(["mindmap", "edit", topic.id.uuidString, "--title", "First edit", "--studyset", study.id])
        let first = try XCTUnwrap(db.studyMindMap(id: study.id))
        try runCLI(["outline", "edit", topic.id.uuidString, "--title", "Second edit", "--studyset", study.id])
        let second = try XCTUnwrap(db.studyMindMap(id: study.id))
        XCTAssertEqual(try StudyXmindMigration.decodeWorkbook(second.payload).sheets[0].find(topic.id)?.title, "Second edit")
        let history = db.getSetting(forKey: "cli.undo_stack_v1")

        try db.executeRaw("""
            CREATE TRIGGER fail_history_write BEFORE INSERT ON app_kv WHEN NEW.key = 'cli.redo_stack_v1'
            BEGIN SELECT RAISE(ABORT, 'history write test'); END;
            """)
        let failed = try runCLI(["undo", "--offline"], expectSuccess: false)
        XCTAssertNotEqual(failed.exitCode, 0)
        XCTAssertEqual(try db.studyMindMapRevision(id: study.id), second.revision)
        XCTAssertEqual(try db.studyMindMap(id: study.id)?.payload, second.payload)
        XCTAssertEqual(db.getSetting(forKey: "cli.undo_stack_v1"), history)
        try db.executeRaw("DROP TRIGGER fail_history_write;")

        let document = MarginDocument(title: "Independent source", filePath: "/tmp/source.pdf", format: .pdf, pageCount: 1)
        try db.upsertDocument(document)
        let pending = Excerpt(studySetID: study.id, documentID: document.id, pageIndex: 0, text: "Captured after the CLI rename",
                              linkedNodeID: UUID().uuidString)
        try db.upsertExcerpt(pending)
        for (offset, step) in [("undo", first.payload), ("undo", initial.payload), ("redo", first.payload), ("redo", second.payload)].enumerated() {
            try runCLI([step.0, "--offline"])
            let current = try XCTUnwrap(db.studyMindMap(id: study.id))
            XCTAssertEqual(current.payload, step.1)
            XCTAssertEqual(current.revision, second.revision + offset + 1)
            XCTAssertEqual(db.getExcerpt(id: pending.id)?.text, pending.text)
        }
        XCTAssertTrue(db.listNodes(studySetID: study.id).isEmpty)
    }

    func testNativeWorkbookUndoStopsAtAnIndependentEdit() throws {
        let (db, study, topic) = try nativeUndoFixture()
        try runCLI(["mindmap", "edit", topic.id.uuidString, "--title", "Before external", "--studyset", study.id])
        let externalWriter = try MarginDatabase(path: dbPath)
        let before = try XCTUnwrap(externalWriter.studyMindMap(id: study.id))
        var external = try StudyXmindMigration.decodeWorkbook(before.payload)
        external.sheets[0].root.notes = "Independent native work"
        let externalPayload = try JSONEncoder().encode(external)
        _ = try XCTUnwrap(externalWriter.saveStudyMindMap(id: study.id, payload: externalPayload, expectedRevision: before.revision))
        try runCLI(["outline", "edit", topic.id.uuidString, "--title", "After external", "--studyset", study.id])
        try runCLI(["undo", "--offline"])
        let current = try XCTUnwrap(db.studyMindMap(id: study.id))
        XCTAssertEqual(current.payload, externalPayload)
        let undo = db.getSetting(forKey: "cli.undo_stack_v1")
        let redo = db.getSetting(forKey: "cli.redo_stack_v1")
        let conflict = try runCLI(["undo", "--offline"], expectSuccess: false)
        XCTAssertNotEqual(conflict.exitCode, 0)
        XCTAssertEqual(try db.studyMindMapRevision(id: study.id), current.revision)
        XCTAssertEqual(try db.studyMindMap(id: study.id)?.payload, externalPayload)
        XCTAssertEqual(db.getSetting(forKey: "cli.undo_stack_v1"), undo)
        XCTAssertEqual(db.getSetting(forKey: "cli.redo_stack_v1"), redo)
    }

    func testOfflineLayoutHistoryRestoresStyleAndPreservesOtherStudySettings() throws {
        let (db, study, _) = try nativeUndoFixture()
        let initial = try XCTUnwrap(db.studyMindMap(id: study.id))
        try runCLI(["mindmap", "layout", "--style", "tree-down", "--studyset", study.id])
        let changed = try XCTUnwrap(db.studyMindMap(id: study.id))
        var renamed = try XCTUnwrap(db.getStudySet(id: study.id))
        XCTAssertEqual(renamed.layoutStyle, .treeDown)
        renamed.title = "Independent study rename"
        try db.upsertStudySet(renamed)
        try runCLI(["undo", "--offline"])
        XCTAssertEqual(db.getStudySet(id: study.id)?.title, renamed.title)
        XCTAssertEqual(db.getStudySet(id: study.id)?.layoutStyle, study.layoutStyle)
        XCTAssertEqual(try db.studyMindMap(id: study.id)?.payload, initial.payload)
        try runCLI(["redo", "--offline"])
        XCTAssertEqual(db.getStudySet(id: study.id)?.layoutStyle, .treeDown)
        XCTAssertEqual(try db.studyMindMap(id: study.id)?.payload, changed.payload)
    }

    func testOfflineSnapshotFromBeforeWorkbookSupportLeavesNativeEditsIntact() throws {
        let (db, study, _) = try nativeUndoFixture()
        let snapshot = try XCTUnwrap(db.studyMindMap(id: study.id))
        let old: [String: Any] = [
            "id": "pre-workbook-entry", "actionName": "Old study edit", "scope": "studyset:\(study.id)",
            "studySetID": study.id, "capturedAt": 0, "excerpts": [], "nodes": [], "annotations": [],
            "frames": [], "crossLinks": [], "flashcards": []
        ]
        let raw = try JSONSerialization.data(withJSONObject: [old])
        try db.setSettingChecked(String(decoding: raw, as: UTF8.self), forKey: "cli.undo_stack_v1")
        try runCLI(["undo", "--offline"])
        try runCLI(["redo", "--offline"])
        XCTAssertEqual(try db.studyMindMapRevision(id: study.id), snapshot.revision)
        XCTAssertEqual(try db.studyMindMap(id: study.id)?.payload, snapshot.payload)
    }

    func testNativeTopicKeepsSourceThroughMergeCommentClozeAndDeletionUndo() throws {
        let (db, study, topic) = try nativeUndoFixture()
        let doc = MarginDocument(title: "Source", filePath: tempDirURL.appendingPathComponent("source.pdf").path, format: .pdf, pageCount: 1)
        try makeTestAcademicPDF(at: URL(fileURLWithPath: doc.filePath), pageCount: 1)
        try db.upsertDocument(doc)
        var attached = study
        attached.documentIDs = [doc.id]
        attached.activeDocumentID = doc.id
        try db.upsertStudySet(attached)
        let source = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 0, text: "Study this passage.")
        try db.upsertExcerpt(source)
        let initial = try XCTUnwrap(db.studyMindMap(id: study.id))
        var workbook = try StudyXmindMigration.decodeWorkbook(initial.payload)
        workbook.sheets[0].update(topic.id) { $0.notes = "My independent notes" }
        try StudyXmindMigration.saveCommandWorkbook(workbook, studyID: study.id, expectedRevision: initial.revision, database: db)
        try runCLI(["excerpt", "merge", source.id, "--into-node", topic.id.uuidString, "--studyset", study.id])
        func saved() throws -> Workbook { try StudyXmindMigration.openWorkbook(studyID: study.id, database: db).workbook }
        let merged = try saved()
        XCTAssertEqual(merged.sheets[0].allTopics.count, 2)
        XCTAssertEqual(StudyXmindMigration.excerptIDs(for: try XCTUnwrap(merged.sheets[0].find(topic.id))), [source.id])
        XCTAssertTrue(StudyXmindMigration.captureIDs(in: merged).contains(source.id))
        XCTAssertEqual(db.getExcerpt(id: source.id)?.linkedNodeID, topic.id.uuidString)

        try runCLI(["excerpt", "comment", source.id, "--text", "Source comment"])
        try runCLI(["excerpt", "cloze", source.id, "--target", "passage"])
        try runCLI(["excerpt", "color", source.id, "--color", "7"])
        let annotated = try XCTUnwrap(saved().sheets[0].find(topic.id))
        XCTAssertTrue(annotated.notes.contains("My independent notes"))
        XCTAssertTrue(annotated.notes.contains("{{c1::passage}}"))
        XCTAssertTrue(annotated.notes.contains("Source comment"))
        XCTAssertEqual(annotated.style.fill, MarginTokens.swatch(7).cardHeader.hexString)
        try runCLI(["excerpt", "delete", source.id])
        XCTAssertTrue(StudyXmindMigration.excerptIDs(for: try XCTUnwrap(saved().sheets[0].find(topic.id))).isEmpty)
        try runCLI(["undo", "--offline"])
        XCTAssertEqual(try saved().sheets[0].find(topic.id), annotated)
        XCTAssertEqual(db.getExcerpt(id: source.id)?.colorIndex, 7)

        try runCLI(["excerpt", "create-text", "--doc", doc.id, "--studyset", study.id, "--text", "Additional source",
                    "--title", "Child of native topic", "--parent-node", topic.id.uuidString])
        let withChild = try saved()
        XCTAssertEqual(withChild.sheets[0].allTopics.count, 3)
        let child = try XCTUnwrap(withChild.sheets[0].find(topic.id)?.children.first)
        XCTAssertEqual(child.title, "Child of native topic")
        XCTAssertEqual(StudyXmindMigration.excerptIDs(for: child).count, 1)
        XCTAssertTrue(db.listNodes(studySetID: study.id).isEmpty)
    }

    // MARK: - CLI Binary Discovery & Execution Harness

    private static var cachedCLIBinaryURL: URL?

    private static func resolveOrBuildCLIBinary() throws -> URL {
        if let envBin = ProcessInfo.processInfo.environment["AEXUS_CLI_BIN"], !envBin.isEmpty {
            guard FileManager.default.isExecutableFile(atPath: envBin) else {
                throw NSError(domain: "V3FullCLISurfaceTests", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "AEXUS_CLI_BIN must name an executable prebuilt CLI: \(envBin)"
                ])
            }
            return URL(fileURLWithPath: envBin)
        }
        if let cached = cachedCLIBinaryURL, FileManager.default.isExecutableFile(atPath: cached.path) {
            return cached
        }

        // Check sibling of active XCTest bundle (e.g. `/tmp/margin_build_M10/arm64-apple-macosx/debug/aexus-margin`)
        let testBundleDir = Bundle(for: V3FullCLISurfaceTests.self).bundleURL.deletingLastPathComponent()
        let siblingCandidate = testBundleDir.appendingPathComponent("aexus-margin")
        if FileManager.default.isExecutableFile(atPath: siblingCandidate.path) {
            cachedCLIBinaryURL = siblingCandidate
            return siblingCandidate
        }

        // Build `aexus-margin` into isolated `/tmp/margin_build_M10` scratch path
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scratchPath = ProcessInfo.processInfo.environment["M10_SCRATCH_PATH"] ?? "/tmp/margin_build_M10"

        var env = ProcessInfo.processInfo.environment
        env["AEXUS_HEADLESS_TEST"] = "1"
        let build = try runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--scratch-path", scratchPath, "--product", "aexus-margin"],
            currentDirectory: repoRoot,
            environment: env,
            timeout: 900
        )
        guard build.exitCode == 0 else {
            throw NSError(domain: "V3FullCLISurfaceTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to build aexus-margin: \(build.stderr)"])
        }

        let showBin = try runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--scratch-path", scratchPath, "--show-bin-path"],
            currentDirectory: repoRoot,
            environment: env,
            timeout: 60
        )
        guard showBin.exitCode == 0 else {
            throw NSError(domain: "V3FullCLISurfaceTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Cannot resolve CLI build directory: \(showBin.stderr)"])
        }
        let binDir = showBin.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let builtURL = URL(fileURLWithPath: binDir).appendingPathComponent("aexus-margin")
        guard FileManager.default.isExecutableFile(atPath: builtURL.path) else {
            throw NSError(domain: "V3FullCLISurfaceTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "aexus-margin binary missing at \(builtURL.path)"])
        }
        cachedCLIBinaryURL = builtURL
        return builtURL
    }

    struct CLIResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let stdoutData: Data
    }

    /// File-backed streams cannot fill a pipe while the parent waits for exit.
    /// Each process gets its own directory and a deadline; only that child PID is terminated.
    private static func runProcess(
        executable: URL,
        arguments: [String],
        currentDirectory: URL? = nil,
        environment: [String: String]? = nil,
        stdinText: String? = nil,
        timeout: TimeInterval = 180
    ) throws -> CLIResult {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-cli-process-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let stdoutURL = directory.appendingPathComponent("stdout")
        let stderrURL = directory.appendingPathComponent("stderr")
        let stdinURL = directory.appendingPathComponent("stdin")
        try Data().write(to: stdoutURL)
        try Data().write(to: stderrURL)
        try Data((stdinText ?? "").utf8).write(to: stdinURL)
        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        defer { try? stdoutHandle.close() }
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        defer { try? stderrHandle.close() }
        let stdinHandle = try FileHandle(forReadingFrom: stdinURL)
        defer { try? stdinHandle.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        process.environment = environment ?? ProcessInfo.processInfo.environment
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        process.standardInput = stdinHandle
        let completed = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in _ = completed.signal() }
        try process.run()

        let timedOut = completed.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            if process.isRunning { process.terminate() }
            if completed.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                _ = completed.wait(timeout: .now() + 2)
            }
        }

        let stdoutData = try Data(contentsOf: stdoutURL)
        let stderrData = try Data(contentsOf: stderrURL)
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        if timedOut {
            throw NSError(domain: "V3FullCLISurfaceTests", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Subprocess timed out after \(Int(timeout))s: \(executable.lastPathComponent) \(arguments.joined(separator: " "))\nstdout: \(stdout.suffix(4000))\nstderr: \(stderr.suffix(4000))"
            ])
        }
        return CLIResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr, stdoutData: stdoutData)
    }

    @discardableResult
    private func runCLI(
        _ args: [String],
        includeDBAndSocket: Bool = true,
        stdinText: String? = nil,
        expectSuccess: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> CLIResult {
        var fullArgs: [String] = []
        if includeDBAndSocket {
            fullArgs += ["--db", dbPath, "--socket", sockPath]
        }
        fullArgs += args

        var env = ProcessInfo.processInfo.environment
        env["AEXUS_HEADLESS_TEST"] = "1"
        env["AEXUS_MARGIN_DB"] = dbPath
        env["AEXUS_MARGIN_SOCK"] = sockPath
        env["NO_COLOR"] = "1"
        let result = try Self.runProcess(
            executable: cliBinaryURL,
            arguments: fullArgs,
            environment: env,
            stdinText: stdinText
        )
        if expectSuccess {
            XCTAssertEqual(
                result.exitCode,
                0,
                "CLI failed (`aexus-margin \(args.joined(separator: " "))`) exit=\(result.exitCode)\nstdout: \(result.stdout)\nstderr: \(result.stderr)",
                file: file,
                line: line
            )
        }
        return result
    }

    private func parseJSONDict(_ res: CLIResult, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: res.stdoutData)
        guard let dict = obj as? [String: Any] else {
            XCTFail("Expected JSON dictionary, got: \(res.stdout)", file: file, line: line)
            return [:]
        }
        return dict
    }

    private func parseJSONArray(_ res: CLIResult, file: StaticString = #filePath, line: UInt = #line) throws -> [[String: Any]] {
        let obj = try JSONSerialization.jsonObject(with: res.stdoutData)
        if let arr = obj as? [[String: Any]] {
            return arr
        }
        if let dict = obj as? [String: Any] {
            for key in ["items", "documents", "studySets", "excerpts", "nodes", "frames", "links", "cards", "decks", "folders", "rows", "results"] {
                if let nested = dict[key] as? [[String: Any]] {
                    return nested
                }
            }
        }
        XCTFail("Expected JSON array or keyed list, got: \(res.stdout)", file: file, line: line)
        return []
    }

    private func extractEntityID(from dict: [String: Any], entityKeys: [String] = ["id", "documentID", "studySetID", "excerptID", "nodeID", "frameID", "linkID", "folderID"]) -> String? {
        for k in entityKeys {
            if let s = dict[k] as? String, !s.isEmpty { return s }
        }
        for nestedKey in ["document", "studySet", "excerpt", "node", "frame", "link", "folder", "item"] {
            if let sub = dict[nestedKey] as? [String: Any], let id = sub["id"] as? String, !id.isEmpty {
                return id
            }
        }
        if let docs = dict["documents"] as? [[String: Any]], let firstID = docs.first?["id"] as? String {
            return firstID
        }
        return nil
    }

    private func makeTestAcademicPDF(at url: URL, pageCount: Int = 3) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            XCTFail("Failed to allocate PDF consumer")
            return
        }
        let pdfOutlines = NSMutableArray()
        for idx in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(mediaBox)

            let lines = [
                ("Section \(idx + 1): Spatial Externalization 空间外化认知理论", 20.0, 720.0),
                ("Formula \(idx + 1): Stability S_next = S * exp(w_8 * (11 - D))", 16.0, 668.0),
                ("MarginNote 4 CLI E2E AnchorKeyword\(idx + 1) 双语离线检索与 OCR 验证。", 15.0, 616.0)
            ]
            for (txt, sz, y) in lines {
                let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, sz, nil)
                let attr = NSAttributedString(string: txt, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1.0)
                ])
                let ctLine = CTLineCreateWithAttributedString(attr)
                ctx.saveGState()
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: 52, y: y)
                CTLineDraw(ctLine, ctx)
                ctx.restoreGState()
            }
            ctx.endPDFPage()
            _ = pdfOutlines
        }
        ctx.closePDF()

        // Attach real PDFOutline hierarchy via PDFKit so `doc toc` returns deterministic entries
        if let doc = PDFDocument(url: url) {
            let root = PDFOutline()
            for idx in 0..<pageCount {
                if let page = doc.page(at: idx) {
                    let child = PDFOutline()
                    child.label = "Chapter \(idx + 1): Spatial Cognition"
                    child.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 760))
                    root.insertChild(child, at: idx)
                }
            }
            doc.outlineRoot = root
            doc.write(to: url)
        }
    }

    // MARK: - 1. Global Flags (`--version`, `--help`, `completion`, Semantic Error Exit Codes)

    func testCLIGlobalFlagsHelpVersionCompletionsAndSemanticErrorCodes() throws {
        let verRes = try runCLI(["--version", "--json"], includeDBAndSocket: false)
        let verJSON = try parseJSONDict(verRes)
        XCTAssertEqual(verJSON["name"] as? String, "aexus-margin")
        XCTAssertNotNil(verJSON["version"] as? String)

        let helpRes = try runCLI(["--help", "--json"], includeDBAndSocket: false)
        let helpJSON = try parseJSONDict(helpRes)
        let helpText = try XCTUnwrap(helpJSON["help"] as? String)
        XCTAssertTrue(helpText.contains("doc"))
        XCTAssertTrue(helpText.contains("excerpt"))
        XCTAssertTrue(helpText.contains("review"))
        XCTAssertTrue(helpText.contains("export"))

        let zshComp = try runCLI(["completion", "zsh"], includeDBAndSocket: false)
        XCTAssertTrue(zshComp.stdout.contains("aexus-margin"))
        let bashComp = try runCLI(["completion", "bash", "--json"], includeDBAndSocket: false)
        let bashJSON = try parseJSONDict(bashComp)
        XCTAssertEqual(bashJSON["shell"] as? String, "bash")

        // Unknown command -> non-zero exit code + structured JSON error on stderr
        let badCmd = try runCLI(["nonexistent-subcommand-xyz", "--json"], expectSuccess: false)
        XCTAssertNotEqual(badCmd.exitCode, 0, "Unknown command must exit with non-zero status")
        let errData = try XCTUnwrap(badCmd.stderr.data(using: .utf8))
        let errJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: errData) as? [String: Any])
        XCTAssertEqual(errJSON["ok"] as? Bool, false)

        // Missing entity -> non-zero exit code
        let missingDoc = try runCLI(["doc", "info", "nonexistent-doc-id-999", "--json"], expectSuccess: false)
        XCTAssertNotEqual(missingDoc.exitCode, 0, "Missing document lookup must return non-zero exit code")
    }

    // MARK: - 2. Document, Folder/Library, StudySet & Excerpt (Text + Offline Vision OCR + Cloze) E2E

    func testPDFFoldCLIPreservesIDAndRejectsOutOfRangePages() throws {
        let pdf = tempDirURL.appendingPathComponent("fold-cli.pdf")
        try makeTestAcademicPDF(at: pdf)
        let imported = try runCLI(["doc", "import", pdf.path, "--json"])
        let id = try XCTUnwrap(extractEntityID(from: parseJSONDict(imported)))
        let add = try parseJSONDict(runCLI(["doc", "fold", "add", id, "--pages", "1-3",
                                          "--from", "0.2", "--to", "0.8", "--title", "答案", "--json"]))
        XCTAssertEqual(add["action"] as? String, "added")
        let saved = try JSONDecoder().decode([PDFReadingFold].self, from: runCLI(["doc", "fold", "list", id, "--json"]).stdoutData)
        let fold = try XCTUnwrap(saved.first)
        XCTAssertEqual(fold.bands, [.init(pageIndex: 0, from: 0.2, to: 1),
                                    .init(pageIndex: 1, from: 0, to: 1), .init(pageIndex: 2, from: 0, to: 0.8)])

        try runCLI(["doc", "fold", "update", id, fold.id.uuidString, "--pages", "2", "--from", "0.3", "--json"])
        let impossible = try runCLI(["doc", "fold", "add", id, "--pages", "1-\(Int.max)", "--json"], expectSuccess: false)
        XCTAssertEqual(impossible.exitCode, 4)
        let updated = try JSONDecoder().decode([PDFReadingFold].self, from: runCLI(["doc", "fold", "list", id, "--json"]).stdoutData)
        XCTAssertEqual(updated.map(\.id), [fold.id])
        XCTAssertEqual(updated.first?.title, "答案")
        XCTAssertEqual(updated.first?.bands, [.init(pageIndex: 1, from: 0.3, to: 1)])

        let png = tempDirURL.appendingPathComponent("selected-fold.png")
        let export = try parseJSONDict(runCLI(["doc", "fold", "export", id, fold.id.uuidString, "--out", png.path, "--json"]))
        XCTAssertEqual(export["pageCount"] as? Int, 1)
        XCTAssertEqual(export["foldID"] as? String, fold.id.uuidString)
        XCTAssertGreaterThan(export["pixelHeight"] as? Int ?? 0, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: png.path))

        try runCLI(["doc", "fold", "remove", id, fold.id.uuidString, "--json"])
        XCTAssertTrue(try parseJSONArray(runCLI(["doc", "fold", "list", id, "--json"])).isEmpty)
    }

    func testFullDocumentLibraryStudySetAndExcerptLifecycleWithVisionOCR() throws {
        let pdfURL = tempDirURL.appendingPathComponent("cognitive_science_v3.pdf")
        try makeTestAcademicPDF(at: pdfURL, pageCount: 3)

        let mdURL = tempDirURL.appendingPathComponent("supplement_notes.md")
        try "# 范畴论与记忆网络\n\n函子保持态射复合结构：$F(g \\circ f) = F(g) \\circ F(f)$。\n".write(to: mdURL, atomically: true, encoding: .utf8)

        // Folder creation & listing
        let folderCreate = try runCLI(["folder", "create", "--name", "V3 认知专刊", "--json"])
        let folderID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(folderCreate)))
        let folderList = try parseJSONArray(try runCLI(["folder", "list", "--json"]))
        XCTAssertTrue(folderList.contains(where: { ($0["id"] as? String) == folderID }))

        // Import PDF + Markdown
        let importPDF = try runCLI(["doc", "import", pdfURL.path, "--folder", folderID, "--tags", "精读,OCR", "--json"])
        let pdfDocID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(importPDF)))

        let importMDQuiet = try runCLI(["doc", "import", mdURL.path, "--quiet"])
        let mdDocID = importMDQuiet.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).first ?? ""
        XCTAssertFalse(mdDocID.isEmpty, "--quiet import should emit document ID for Unix piping")

        // Doc list, info, toc, offline Vision OCR, bookmark, trash & restore
        let docList = try parseJSONArray(try runCLI(["doc", "list", "--json"]))
        XCTAssertGreaterThanOrEqual(docList.count, 2)

        let docInfo = try parseJSONDict(try runCLI(["doc", "info", pdfDocID, "--json"]))
        XCTAssertFalse(docInfo.isEmpty)

        let tocRes = try runCLI(["doc", "toc", pdfDocID, "--json"])
        XCTAssertTrue(tocRes.stdout.contains("Chapter 1"))

        let ocrRes = try runCLI(["doc", "ocr", pdfDocID, "--page", "1", "--json"])
        let ocrJoined = ocrRes.stdout
        XCTAssertTrue(ocrJoined.contains("Spatial") || ocrJoined.contains("Formula") || ocrJoined.contains("空间"), "Offline Vision OCR should recognize vector text on page 1")

        _ = try runCLI(["doc", "delete", mdDocID, "--json"])
        _ = try runCLI(["doc", "restore", mdDocID, "--json"])

        // Probe top-level `library` command if routed in `main.swift`
        let helpProbe = try runCLI(["--help"], includeDBAndSocket: false).stdout
        if helpProbe.contains("library") {
            let libStats = try runCLI(["library", "stats", "--json"], expectSuccess: false)
            if libStats.exitCode == 0 {
                let statsDict = try parseJSONDict(libStats)
                XCTAssertFalse(statsDict.isEmpty)
            }
        }

        // StudySet create (`studyset` & `study` alias check), attach/detach, excerpt creation & OCR rect
        let ssCreate = try runCLI(["studyset", "create", "--title", "V3 端到端闭环学习集", "--doc", pdfDocID, "--json"])
        let ssID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(ssCreate)))

        _ = try runCLI(["studyset", "attach-doc", ssID, "--doc", mdDocID, "--json"])
        let ssInfo = try parseJSONDict(try runCLI(["studyset", "info", ssID, "--json"]))
        XCTAssertTrue("\(ssInfo)".contains(pdfDocID))
        _ = try runCLI(["studyset", "detach-doc", ssID, "--doc", mdDocID, "--json"])

        // Create text excerpt with auto mindmap node
        let exCreate = try runCLI([
            "excerpt", "create",
            "--studyset", ssID,
            "--doc", pdfDocID,
            "--page", "1",
            "--text", "FSRS Stability 定理与主动回忆闭环",
            "--color", "2",
            "--rect", "0.10,0.68,0.78,0.08",
            "--json"
        ])
        let exDict = try parseJSONDict(exCreate)
        let exID = try XCTUnwrap(extractEntityID(from: exDict, entityKeys: ["id", "excerptID"]))

        // Cloze emphasis on excerpt
        _ = try runCLI(["excerpt", "cloze", exID, "--target", "Stability", "--json"])

        // Rect offline Vision OCR excerpt (`ocr-rect`)
        let ocrRectRes = try runCLI([
            "excerpt", "ocr-rect",
            "--studyset", ssID,
            "--doc", pdfDocID,
            "--page", "1",
            "--rect", "0.06,0.55,0.88,0.35",
            "--color", "1",
            "--json"
        ])
        let ocrRectDict = try parseJSONDict(ocrRectRes)
        XCTAssertNotNil(extractEntityID(from: ocrRectDict, entityKeys: ["id", "excerptID"]))

        let exList = try parseJSONArray(try runCLI(["excerpt", "list", "--studyset", ssID, "--json"]))
        XCTAssertGreaterThanOrEqual(exList.count, 2)

        // Full-text search across imported PDF + excerpts
        let searchHits = try runCLI(["search", "AnchorKeyword1", "--json"])
        XCTAssertTrue(searchHits.stdout.contains("AnchorKeyword1"))
    }

    // MARK: - 3. MindMap Multi-Branch Tree, Reparent, Merge, Frames, CrossLinks, 5 Layouts & Bidirectional Outline

    func testMindMapNodesFramesLinksFiveLayoutsAndBidirectionalOutlineCLI() throws {
        let ssCreate = try runCLI(["studyset", "create", "--title", "脑图大纲双向同步压测集", "--json"])
        let ssID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(ssCreate)))

        // List initial root node if present
        let initialNodes = try parseJSONArray(try runCLI(["mindmap", "list", "--studyset", ssID, "--json"]))
        let rootID = (initialNodes.first?["id"] as? String)

        // Create 3 chapter nodes and 15 child nodes via `mindmap`
        var chapterIDs: [String] = []
        for ch in 1...3 {
            var args = [
                "mindmap", "create",
                "--studyset", ssID,
                "--title", "第 \(ch) 篇：核心认知结构",
                "--body", "章节导读与 {{c1::关键命题 \(ch)}}",
                "--color", "\(ch)",
                "--json"
            ]
            if let rootID { args += ["--parent", rootID] }
            let chID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(try runCLI(args))))
            chapterIDs.append(chID)

            for item in 1...5 {
                _ = try runCLI([
                    "mindmap", "create",
                    "--studyset", ssID,
                    "--parent", chID,
                    "--title", "命题 \(ch).\(item)",
                    "--body", "推导细节 $x_{\(item)} \\in \\mathbb{R}^n$",
                    "--color", "\((ch + item) % 16)",
                    "--json"
                ])
            }
        }

        // Update, comment-add, tag-add, reparent, merge
        let targetNode = chapterIDs[1]
        _ = try runCLI(["mindmap", "update", targetNode, "--title", "第 2 篇（已修订）：双色带结构", "--color", "8", "--json"])
        _ = try runCLI(["mindmap", "comment-add", targetNode, "--text", "补充批注：支持 Markdown 与公式渲染", "--json"])
        _ = try runCLI(["mindmap", "tag-add", targetNode, "--tag", "核心必考", "--json"])

        let mergeA = try XCTUnwrap(extractEntityID(from: try parseJSONDict(try runCLI([
            "mindmap", "create", "--studyset", ssID, "--parent", chapterIDs[0], "--title", "待合并卡 A", "--body", "摘录段落 Alpha", "--json"
        ]))))
        let mergeB = try XCTUnwrap(extractEntityID(from: try parseJSONDict(try runCLI([
            "mindmap", "create", "--studyset", ssID, "--parent", chapterIDs[0], "--title", "待合并卡 B", "--body", "摘录段落 Beta", "--json"
        ]))))
        _ = try runCLI(["mindmap", "merge", mergeA, mergeB, "--json"])

        // Frame & CrossLink lifecycle
        let frameCreate = try runCLI([
            "frame", "create",
            "--studyset", ssID,
            "--title", "重点定理总结框",
            "--nodes", "\(chapterIDs[0]),\(chapterIDs[1])",
            "--color", "15",
            "--json"
        ])
        let frameID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(frameCreate)))
        let frames = try parseJSONArray(try runCLI(["frame", "list", "--studyset", ssID, "--json"]))
        XCTAssertTrue(frames.contains(where: { ($0["id"] as? String) == frameID }))

        let linkCreate = try runCLI([
            "link", "create",
            "--studyset", ssID,
            "--from", chapterIDs[0],
            "--to", chapterIDs[2],
            "--label", "跨章互证",
            "--json"
        ])
        let linkID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(linkCreate)))
        let links = try parseJSONArray(try runCLI(["link", "list", "--studyset", ssID, "--json"]))
        XCTAssertTrue(links.contains(where: { ($0["id"] as? String) == linkID }))

        // Recompute layout across all 5 styles via CLI
        for style in ["treeRight", "framework", "treeDown", "radial", "freeform"] {
            _ = try runCLI(["mindmap", "layout", "--studyset", ssID, "--style", style, "--json"])
        }

        // Bidirectional Outline CLI (`tree`, `indent`, `outdent`, `fold`, `unfold`)
        let outlineTreeBefore = try runCLI(["outline", "tree", "--studyset", ssID, "--json"])
        XCTAssertTrue(outlineTreeBefore.stdout.contains("第 2 篇（已修订）"))

        _ = try runCLI(["outline", "indent", chapterIDs[2], "--json"])
        let nodeAfterIndent = try parseJSONDict(try runCLI(["mindmap", "get", chapterIDs[2], "--json"]))
        let reparentedParent = (nodeAfterIndent["parentID"] as? String) ?? ((nodeAfterIndent["node"] as? [String: Any])?["parentID"] as? String)
        XCTAssertEqual(reparentedParent, chapterIDs[1], "Outline indent must bidirectionally update MindMapNode.parentID")

        _ = try runCLI(["outline", "outdent", chapterIDs[2], "--json"])
        _ = try runCLI(["outline", "fold", chapterIDs[0], "--json"])
        _ = try runCLI(["outline", "unfold", chapterIDs[0], "--json"])

        _ = try runCLI(["frame", "delete", frameID, "--json"])
        _ = try runCLI(["link", "delete", linkID, "--json"])
    }

    // MARK: - 4. FSRS v5 Review Lifecycle & Deep Binary Verification of All Exporters

    func testReviewFSRSv5FourGradeSchedulingAndAllExportFormatsDeepVerification() throws {
        let pdfURL = tempDirURL.appendingPathComponent("export_source.pdf")
        try makeTestAcademicPDF(at: pdfURL, pageCount: 2)

        let docID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(try runCLI(["doc", "import", pdfURL.path, "--json"]))))
        let ssID = try XCTUnwrap(extractEntityID(from: try parseJSONDict(try runCLI(["studyset", "create", "--title", "全格式导出与FSRS验证集", "--doc", docID, "--json"]))))

        for idx in 1...4 {
            _ = try runCLI([
                "excerpt", "create",
                "--studyset", ssID,
                "--doc", docID,
                "--page", "\((idx % 2) + 1)",
                "--text", "核心概念 \(idx)：{{c1::空间锚点记忆法 \(idx)}} 结合 $E_\(idx) = mc^2$",
                "--color", "\(idx)",
                "--rect", "0.10,\(0.20 + Double(idx) * 0.12),0.75,0.07",
                "--json"
            ])
        }

        // Generate flashcards from StudySet & rate across 4 FSRS grades (`1`, `2`, `3`, `4`)
        _ = try runCLI(["review", "generate", "--studyset", ssID, "--json"])
        let dueCards = try parseJSONArray(try runCLI(["review", "due", "--studyset", ssID, "--json"]))
        XCTAssertGreaterThanOrEqual(dueCards.count, 4, "Should generate due flashcards from Cloze/excerpts")

        let grades = ["1", "2", "3", "4"]
        for (i, grade) in grades.enumerated() where i < dueCards.count {
            if let cardID = dueCards[i]["id"] as? String {
                let rateRes = try runCLI(["review", "rate", cardID, "--grade", grade, "--algo", "fsrs", "--json"])
                let rateDict = try parseJSONDict(rateRes)
                XCTAssertFalse(rateDict.isEmpty)
            }
        }

        let statsDict = try parseJSONDict(try runCLI(["review", "stats", "--studyset", ssID, "--json"]))
        XCTAssertFalse(statsDict.isEmpty)
        let heatmapRes = try runCLI(["review", "heatmap", "--studyset", ssID, "--json"])
        XCTAssertFalse(heatmapRes.stdout.isEmpty)

        // Export all formats & run deep binary/format validation
        let exportDir = tempDirURL.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let mdOut = exportDir.appendingPathComponent("notes.md")
        let apkgOut = exportDir.appendingPathComponent("deck.apkg")
        let opmlOut = exportDir.appendingPathComponent("outline.opml")
        let pdfOut = exportDir.appendingPathComponent("annotated.pdf")
        let pngOut = exportDir.appendingPathComponent("mindmap.png")
        let svgOut = exportDir.appendingPathComponent("mindmap.svg")
        let pkgOut = exportDir.appendingPathComponent("archive.marginpkg")

        _ = try runCLI(["export", "markdown", "--studyset", ssID, "--output", mdOut.path, "--json"])
        _ = try runCLI(["export", "anki", "--studyset", ssID, "--output", apkgOut.path, "--json"])
        _ = try runCLI(["export", "opml", "--studyset", ssID, "--output", opmlOut.path, "--json"])
        _ = try runCLI(["export", "pdf", "--studyset", ssID, "--doc", docID, "--pdf-mode", "editable", "--output", pdfOut.path, "--json"])
        _ = try runCLI(["export", "png", "--studyset", ssID, "--output", pngOut.path, "--json"])
        _ = try runCLI(["export", "svg", "--studyset", ssID, "--output", svgOut.path, "--json"])
        _ = try runCLI(["export", "pkg", "--studyset", ssID, "--output", pkgOut.path, "--json"])

        // 4A. Markdown check
        let mdContent = try String(contentsOf: mdOut, encoding: .utf8)
        XCTAssertTrue(mdContent.contains("全格式导出与FSRS验证集"))
        XCTAssertTrue(mdContent.contains("空间锚点记忆法"))

        // 4B. Anki `.apkg` ZIP magic + SQLite `PRAGMA integrity_check`
        let apkgBytes = try Data(contentsOf: apkgOut)
        XCTAssertGreaterThan(apkgBytes.count, 512)
        XCTAssertEqual(apkgBytes[0], 0x50) // 'P'
        XCTAssertEqual(apkgBytes[1], 0x4B) // 'K'
        let unzipDir = exportDir.appendingPathComponent("apkg_unzip", isDirectory: true)
        try FileManager.default.createDirectory(at: unzipDir, withIntermediateDirectories: true)
        let unzip = try Self.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-q", apkgOut.path, "-d", unzipDir.path],
            timeout: 60
        )
        XCTAssertEqual(unzip.exitCode, 0)
        let ankiDBPath = FileManager.default.fileExists(atPath: unzipDir.appendingPathComponent("collection.anki21").path)
            ? unzipDir.appendingPathComponent("collection.anki21").path
            : unzipDir.appendingPathComponent("collection.anki2").path
        var sqliteHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(ankiDBPath, &sqliteHandle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { if let sqliteHandle { sqlite3_close(sqliteHandle) } }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(sqliteHandle, "SELECT COUNT(*) FROM notes;", -1, &stmt, nil), SQLITE_OK)
        if sqlite3_step(stmt) == SQLITE_ROW {
            XCTAssertGreaterThanOrEqual(sqlite3_column_int(stmt, 0), 4, "Anki SQLite notes table must contain exported cards")
        }
        sqlite3_finalize(stmt)

        // 4C. OPML & SVG strict XML parse
        let opmlParser = XMLParser(data: try Data(contentsOf: opmlOut))
        XCTAssertTrue(opmlParser.parse(), "Exported OPML must be valid well-formed XML")
        let svgParser = XMLParser(data: try Data(contentsOf: svgOut))
        XCTAssertTrue(svgParser.parse(), "Exported SVG must be valid well-formed XML")

        // 4D. Annotated PDF `/Annot` check
        let exportedPDF = try XCTUnwrap(PDFDocument(url: pdfOut))
        XCTAssertEqual(exportedPDF.pageCount, 2)
        let totalAnnots = (0..<exportedPDF.pageCount).reduce(0) { $0 + (exportedPDF.page(at: $1)?.annotations.count ?? 0) }
        XCTAssertGreaterThan(totalAnnots, 0, "Exported annotated PDF must embed real PDFAnnotation highlights")

        // 4E. PNG bitmap dimensions check
        let pngRep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: pngOut)))
        XCTAssertGreaterThan(pngRep.pixelsWide, 200)
        XCTAssertGreaterThan(pngRep.pixelsHigh, 150)

        // 4F. `.marginpkg` lossless round-trip into clean database
        let roundTripDBPath = tempDirURL.appendingPathComponent("roundtrip.sqlite").path
        var importEnvironment = ProcessInfo.processInfo.environment
        importEnvironment["AEXUS_HEADLESS_TEST"] = "1"
        importEnvironment["AEXUS_MARGIN_DB"] = roundTripDBPath
        importEnvironment["NO_COLOR"] = "1"
        let imported = try Self.runProcess(
            executable: cliBinaryURL,
            arguments: ["--db", roundTripDBPath, "--socket", sockPath, "export", "import-pkg", pkgOut.path, "--json"],
            environment: importEnvironment
        )
        XCTAssertEqual(imported.exitCode, 0, "Lossless .marginpkg round-trip import must succeed")
    }

    // MARK: - 5. Live Unix Domain Socket IPC (`aexus-margin ui`) & `ui-snapshot` Headless Probe

    func testLiveUnixSocketIPCAndUISnapshotCLIRoundTrip() async throws {
        let db = try MarginDatabase(path: dbPath)
        let store = await MainActor.run { MarginWorkspaceStore(database: db) }

        let seeded: (ssID: String, targetNodeID: String) = await MainActor.run {
            let doc = MarginDocument(id: "doc-live-ipc", title: "Live IPC PDF", filePath: "/tmp/nonexistent.pdf", pageCount: 30)
            try? db.upsertDocument(doc)
            let ss = store.createStudySet(title: "CLI IPC 在线控制学习集", documentIDs: [doc.id], openImmediately: true)
            let node = store.createNode(title: "IPC 聚焦目标卡", bodyText: "P.12 锚点", parentID: store.nodes.first?.id, colorIndex: 4)!
            var updated = node
            updated.pageIndex = 11
            store.updateNode(updated)
            return (ss.id, node.id)
        }

        let server = MarginIPCServer(socketPath: sockPath) { req in
            await MainActor.run {
                store.handleIPCRequest(req)
            }
        }
        server.start()
        defer { server.stop() }

        // Invoke external `aexus-margin ui` subprocesses against live Unix socket
        let themeCLI = try await Task.detached { [self] in
            try self.runCLI(["ui", "theme", "warmParchment", "--json"])
        }.value
        XCTAssertEqual(themeCLI.exitCode, 0)
        let currentTheme = await MainActor.run { store.theme }
        XCTAssertEqual(currentTheme, .warmParchment)

        let jumpCLI = try await Task.detached { [self] in
            try self.runCLI(["ui", "focus-node", seeded.targetNodeID, "--studyset", seeded.ssID, "--json"])
        }.value
        XCTAssertEqual(jumpCLI.exitCode, 0)
        let focusedAfter = await MainActor.run { (store.focusedNodeID, store.activePageIndex) }
        XCTAssertEqual(focusedAfter.0, seeded.targetNodeID)
        XCTAssertEqual(focusedAfter.1, 11)

        // The shipping CLI must provide 2x PNG + bounds JSON without activating a window.
        let helpOut = try runCLI(["--help"], includeDBAndSocket: false).stdout
        XCTAssertTrue(helpOut.contains("ui-snapshot"))
        if helpOut.contains("ui-snapshot") {
            let snapDir = tempDirURL.appendingPathComponent("cli_snaps", isDirectory: true)
            let boundsJSON = snapDir.appendingPathComponent("bounds.json")
            let snapRes = try runCLI([
                "ui-snapshot",
                "--scene", "library-docs",
                "--theme", "lightWhite",
                "--size", "1320x840",
                "--scale", "2.0",
                "--out", snapDir.path,
                "--bounds-out", boundsJSON.path,
                "--json"
            ])
            XCTAssertEqual(snapRes.exitCode, 0, "The required offscreen snapshot command must succeed")
            let snapDict = try parseJSONDict(snapRes)
            XCTAssertFalse(snapDict.isEmpty)
            XCTAssertEqual(snapDict["issues"] as? [String], [], "Snapshot geometry and silent-window gates must pass")
        }
    }
}
