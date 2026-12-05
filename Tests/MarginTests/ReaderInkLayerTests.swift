import CoreGraphics
import Foundation
import XCTest
import MarginCore
import ReaderEngine
import ReviewEngine

final class ReaderInkLayerTests: XCTestCase {
    @MainActor
    func testReaderWritesCurrentLayerAndReferenceIsReadOnly() async throws {
        let db = try MarginDatabase(path: ":memory:")
        let doc = MarginDocument(title: "Layers", filePath: "/tmp/layer-fixture.pdf")
        try db.upsertDocument(doc)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        let session = ReaderAnnotationSessionController()
        store.openDocument(doc)
        defer { MarginUndoManager.shared.clearHistory(forDocumentID: doc.id) }

        let first = stroke(doc)
        let shared = stroke(doc, kind: .textbox)
        try db.upsertAnnotation(first)
        let persistedFirst = try XCTUnwrap(db.getAnnotation(id: first.id))
        session.recordAndPersistAnnotation(shared, store: store)
        XCTAssertNil(db.getAnnotation(id: first.id)?.inkLayerID)
        XCTAssertNil(db.getAnnotation(id: shared.id)?.effectiveInkLayerID)

        store.editReaderInkLayers(.createOrSelect("订正"), documentID: doc.id)
        let secondLayer = store.readerInkLayers(for: doc.id).activeLayer
        XCTAssertEqual(secondLayer.title, "订正")
        let correction = stroke(doc)
        session.recordAndPersistAnnotation(correction, store: store)
        XCTAssertEqual(db.getAnnotation(id: correction.id)?.inkLayerID, secondLayer.id)
        XCTAssertNil(store.readerInkLayers(for: doc.id).displayOpacity(of: first, recalling: false))

        store.editReaderInkLayers(.overlay(ReaderInkLayer.base.id), documentID: doc.id)
        let overlay = store.readerInkLayers(for: doc.id)
        XCTAssertEqual(overlay.displayOpacity(of: first, recalling: false), 0.35)
        XCTAssertNil(overlay.displayOpacity(of: first, recalling: true))
        XCTAssertFalse(overlay.isEditable(first))
        var changed = first
        changed.colorIndex = 4
        session.recordAndPersistAnnotation(changed, store: store, editing: true)
        session.eraseAnnotations(ids: [first.id, correction.id], store: store)
        XCTAssertEqual(db.getAnnotation(id: first.id), persistedFirst)
        XCTAssertNil(db.getAnnotation(id: correction.id))
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertEqual(db.getAnnotation(id: correction.id)?.inkLayerID, secondLayer.id)
        XCTAssertEqual(store.readerInkLayers(for: doc.id).referenceID, ReaderInkLayer.base.id)

        store.editReaderInkLayers(.bindTextboxes(true), documentID: doc.id)
        let privateText = stroke(doc, kind: .textbox)
        session.recordAndPersistAnnotation(privateText, store: store)
        XCTAssertEqual(db.getAnnotation(id: privateText.id)?.inkLayerID, secondLayer.id)
        store.editReaderInkLayers(.select(ReaderInkLayer.base.id), documentID: doc.id)
        let reopened = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        reopened.openDocument(doc)
        XCTAssertEqual(reopened.readerInkLayers(for: doc.id).layers.map(\.title), ["默认手写层", "订正"])
        XCTAssertNil(reopened.readerInkLayers(for: doc.id).displayOpacity(of: try XCTUnwrap(db.getAnnotation(id: privateText.id)),
                                                                        recalling: false))
        XCTAssertEqual(reopened.readerInkLayers(for: doc.id).displayOpacity(of: shared, recalling: false), 1)
    }

    @MainActor
    func testStudyLayerCatalogAndMarksSurviveMergeUndoAndPortableArchive() async throws {
        let db = try MarginDatabase(path: ":memory:")
        let doc = MarginDocument(title: "Source", filePath: "/tmp/layer-study-fixture.pdf")
        let study = StudySet(title: "Course", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        let session = ReaderAnnotationSessionController()
        store.openStudySet(study)
        defer { MarginUndoManager.shared.clearHistory(forStudySetID: study.id) }

        store.editReaderInkLayers(.createOrSelect("草稿"), documentID: doc.id)
        let draft = store.readerInkLayers(for: doc.id).activeLayer
        let draftInk = stroke(doc, studyID: study.id)
        session.recordAndPersistAnnotation(draftInk, store: store)
        store.editReaderInkLayers(.createOrSelect("总结"), documentID: doc.id)
        let summary = store.readerInkLayers(for: doc.id).activeLayer
        store.editReaderInkLayers(.renameOrMerge(id: draft.id, title: "总结"), documentID: doc.id)
        XCTAssertEqual(db.getAnnotation(id: draftInk.id)?.inkLayerID, summary.id)
        XCTAssertEqual(store.readerInkLayers(for: doc.id).customLayers, [summary])

        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertEqual(db.getAnnotation(id: draftInk.id)?.inkLayerID, draft.id)
        XCTAssertEqual(store.readerInkLayers(for: doc.id).customLayers, [draft, summary])
        store.editReaderInkLayers(.delete(draft.id), documentID: doc.id)
        XCTAssertNil(db.getAnnotation(id: draftInk.id))
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertEqual(db.getAnnotation(id: draftInk.id)?.inkLayerID, draft.id)
        XCTAssertTrue(MarginUndoManager.shared.redo(in: store))
        XCTAssertNil(db.getAnnotation(id: draftInk.id))
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertNil(db.getDocument(id: doc.id)?.inkLayers)

        let duplicate = try MarginStudySetMergeService.merge(sourceStudySetIDs: [study.id], in: db).studySet
        let combined = try MarginStudySetMergeService.merge(sourceStudySetIDs: [study.id, duplicate.id], in: db).studySet
        let catalog = try XCTUnwrap(combined.inkLayersByDocument?[doc.id])
        XCTAssertEqual(Set(catalog.customLayers.map(\.title)), ["草稿", "总结", "草稿 (2)", "总结 (2)"])
        let combinedInk = db.listAnnotations(studySetID: combined.id)
        XCTAssertEqual(Set(combinedInk.compactMap(\.inkLayerID)).count, 2)
        XCTAssertTrue(combinedInk.allSatisfy { ann in catalog.layers.contains { $0.id == ann.inkLayerID } })

        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("layers.marginpkg")
        try MarginPackageArchive.exportPackage(studySetID: combined.id, database: db, to: archive)
        let importedDB = try MarginDatabase(path: folder.appendingPathComponent("import.sqlite").path)
        let imported = try MarginPackageArchive.importPackage(from: archive, database: importedDB)
        XCTAssertEqual(imported.inkLayersByDocument?[doc.id], catalog)
        XCTAssertEqual(Set(importedDB.listAnnotations(studySetID: imported.id).compactMap(\.inkLayerID)),
                       Set(combinedInk.compactMap(\.inkLayerID)))
    }

    @MainActor
    func testPDFExportOnlyIncludesActiveAndReferenceLayers() async throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let pdf = try XCTUnwrap(CGContext(source as CFURL, mediaBox: &bounds, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: 1, alpha: 1)
        pdf.fill(bounds)
        pdf.endPDFPage()
        pdf.closePDF()

        let db = try MarginDatabase(path: ":memory:")
        let doc = MarginDocument(title: "PDF", filePath: source.path)
        let study = StudySet(title: "Course", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        let session = ReaderAnnotationSessionController()
        store.openStudySet(study)
        defer { MarginUndoManager.shared.clearHistory(forStudySetID: study.id) }
        session.recordAndPersistAnnotation(stroke(doc, studyID: study.id), store: store)
        store.editReaderInkLayers(.createOrSelect("订正"), documentID: doc.id)
        session.recordAndPersistAnnotation(stroke(doc, studyID: study.id), store: store)
        let output = directory.appendingPathComponent("annotated.pdf")
        let settings = ExportRequestOptions(pdfOptions: .init(outputMode: .editableAnnotations))
        let active = try ExportCoordinator.exportBuiltinWithReport(format: .annotatedPDF, studySetID: study.id,
                                                                   destinationURL: output, database: db, options: settings)
        XCTAssertTrue(active.detailMessage.contains("1 笔手写"))
        store.editReaderInkLayers(.overlay(ReaderInkLayer.base.id), documentID: doc.id)
        let both = try ExportCoordinator.exportBuiltinWithReport(format: .annotatedPDF, studySetID: study.id,
                                                                 destinationURL: output, database: db, options: settings)
        XCTAssertTrue(both.detailMessage.contains("2 笔手写"))
    }

    private func stroke(_ document: MarginDocument, studyID: String = "", kind: AnnotationKind = .inkPen) -> PageAnnotation {
        PageAnnotation(studySetID: studyID, documentID: document.id, pageIndex: 0, kind: kind,
                       points: [CodablePoint(CGPoint(x: 30, y: 60)), CodablePoint(CGPoint(x: 100, y: 80))],
                       rect: CodableRect(CGRect(x: 30, y: 60, width: 70, height: 20), isNormalized: false),
                       textContent: kind == .textbox ? "测试文本框" : nil)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
