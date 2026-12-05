import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
import MarginCore
import ReviewEngine

final class VirtualPDFReorganizationTests: XCTestCase {
    @MainActor
    func testPageDragPreservesSourceAndRange() async {
        let original = VirtualPDFSelection(documentID: "source", firstPage: 1, lastPage: 3)
        let provider = original.dragProvider()
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(VirtualPDFSelection.dragType.identifier))
        let delivered = expectation(description: "Page range delivered to the receiving tab")
        let accepted = VirtualPDFSelection.acceptDrop([provider]) { result in
            XCTAssertEqual(result, original)
            delivered.fulfill()
        }
        XCTAssertTrue(accepted)
        await fulfillment(of: [delivered], timeout: 2)
    }

    @MainActor
    func testNewVirtualDocumentReadsReferencesAndRefreshesWhenSourceChanges() async throws {
        let folder = try workFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let first = try fixture("FIRST", in: folder, database: database)
        let second = try fixture("SECOND", in: folder, database: database)
        let firstBytes = try Data(contentsOf: URL(fileURLWithPath: first.filePath))
        let secondBytes = try Data(contentsOf: URL(fileURLWithPath: second.filePath))
        let service = MarginVirtualPDFService(database: database)
        let pages = try service.pages(from: .init(documentID: second.id, firstPage: 1))
            + service.pages(from: .init(documentID: first.id, firstPage: 0))
            + service.pages(from: .init(documentID: second.id, firstPage: 1))
        let assembled = try service.create(title: "Virtual collection", pages: pages)
        let layout = try XCTUnwrap(assembled.virtualPDF)
        XCTAssertEqual(layout.pages, pages)
        XCTAssertNotEqual(layout.pages[0].id, layout.pages[2].id)
        XCTAssertEqual(try pageLabels(assembled), ["SECOND 2", "FIRST 1", "SECOND 2"])
        XCTAssertEqual(database.getDocumentPageText(documentID: assembled.id, pageIndex: 0)?.rawText, "SECOND 2")
        XCTAssertEqual(service.source(of: assembled, pageIndex: 1)?.document.id, first.id)
        XCTAssertEqual(service.source(of: assembled, pageIndex: 0)?.pageIndex, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: first.filePath)), firstBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: second.filePath)), secondBytes)
        XCTAssertEqual(try service.refreshIfNeeded(assembled).filePath, assembled.filePath)
        XCTAssertThrowsError(try database.deleteDocumentPermanently(id: second.id))

        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openDocument(assembled)
        store.jumpToVirtualPDFSource(document: assembled, pageIndex: 0)
        XCTAssertEqual(store.activeDocument?.id, second.id)
        XCTAssertEqual(store.activePageIndex, 1)
        XCTAssertTrue(store.navigateReadingBack())
        XCTAssertEqual(store.activeDocument?.id, assembled.id)

        let secondURL = URL(fileURLWithPath: second.filePath)
        let replacement = folder.appendingPathComponent("new-source.pdf")
        try writePDF(["NEW SECOND 1", "NEW SECOND 2 CONTENT"], to: replacement)
        try FileManager.default.removeItem(at: secondURL)
        try FileManager.default.moveItem(at: replacement, to: secondURL)
        let refreshed = try service.refreshIfNeeded(assembled)
        XCTAssertNotEqual(refreshed.filePath, assembled.filePath)
        XCTAssertEqual(refreshed.virtualPDF?.pages, pages)
        XCTAssertEqual(try pageLabels(refreshed), ["NEW SECOND 2 CONTENT", "FIRST 1", "NEW SECOND 2 CONTENT"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: assembled.filePath))
    }

    @MainActor
    func testAppendAndReorderRemapEveryAnchorWithoutModifyingPhysicalPDF() async throws {
        let folder = try workFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        var target = try fixture("TARGET", in: folder, database: db)
        let source = try fixture("SOURCE", in: folder, database: db)
        target.bookmarks = [0, 1]
        target.currentPage = 0
        try db.upsertDocument(target)
        let originalPath = target.filePath
        let originalBytes = try Data(contentsOf: URL(fileURLWithPath: originalPath))
        let study = StudySet(title: "Anchors", documentIDs: [target.id])
        try db.upsertStudySet(study)
        let local = Excerpt(studySetID: "", documentID: target.id, pageIndex: 1, text: "local")
        let scoped = Excerpt(studySetID: study.id, documentID: target.id, pageIndex: 0, text: "study")
        let ink = PageAnnotation(studySetID: study.id, documentID: target.id, pageIndex: 0, kind: .inkPen)
        let card = Flashcard(studySetID: study.id, documentID: target.id, pageIndex: 1, frontTitle: "Front", frontPrompt: "", backContent: "Back")
        let node = MindMapNode(studySetID: study.id, title: "Node", documentID: target.id, pageIndex: 0)
        try db.upsertExcerpt(local)
        try db.upsertExcerpt(scoped)
        try db.upsertAnnotation(ink)
        try db.upsertFlashcard(card)
        try db.upsertNode(node)
        let bookmark0 = MarginDocumentTOCResolver.bookmarkNoteKey(documentID: target.id, pageIndex: 0)
        let bookmark1 = MarginDocumentTOCResolver.bookmarkNoteKey(documentID: target.id, pageIndex: 1)
        db.setSetting("first remark", forKey: bookmark0)
        db.setSetting("second remark", forKey: bookmark1)
        try db.upsertDocumentPageText(documentID: target.id, documentTitle: target.title, pageIndex: 1, rawText: "TARGET 2", ocrText: "OCR text")
        let customJSON = try JSONEncoder().encode([TOCItem(title: "Custom heading", pageIndex: 0)])
        db.setSetting(String(decoding: customJSON, as: UTF8.self), forKey: "custom_toc.\(target.id)")

        let service = MarginVirtualPDFService(database: db)
        let added = try service.pages(from: .init(documentID: source.id, firstPage: 0))
        let appended = try service.append(added, to: target)
        XCTAssertEqual(appended.id, target.id)
        XCTAssertEqual(appended.virtualPDF?.basePDFPath, originalPath)
        XCTAssertEqual(try pageLabels(appended), ["TARGET 1", "TARGET 2", "SOURCE 1"])
        XCTAssertEqual(db.getExcerpt(id: scoped.id)?.pageIndex, 0)
        let entries = try XCTUnwrap(appended.virtualPDF?.pages)
        let reordered = try service.replacePages([entries[1], entries[2], entries[0]], in: appended)
        XCTAssertEqual(try pageLabels(reordered), ["TARGET 2", "SOURCE 1", "TARGET 1"])
        XCTAssertEqual(reordered.currentPage, 2)
        XCTAssertEqual(reordered.bookmarks, [0, 2])
        XCTAssertEqual(db.getSetting(forKey: bookmark0), "second remark")
        XCTAssertEqual(db.getSetting(forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: target.id, pageIndex: 2)), "first remark")
        XCTAssertEqual(db.getExcerpt(id: local.id)?.pageIndex, 0)
        XCTAssertEqual(db.getExcerpt(id: scoped.id)?.pageIndex, 2)
        XCTAssertEqual(db.getAnnotation(id: ink.id)?.pageIndex, 2)
        XCTAssertEqual(db.getFlashcard(id: card.id)?.pageIndex, 0)
        XCTAssertEqual(db.getNode(id: node.id)?.pageIndex, 2)
        XCTAssertEqual(db.getDocumentPageText(documentID: target.id, pageIndex: 0)?.ocrText, "OCR text")
        XCTAssertEqual(MarginDocumentTOCResolver.resolve(sourceItems: [], for: reordered, database: db).first?.pageIndex, 2)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: originalPath)), originalBytes)
        XCTAssertNil(try db.updateDocumentReadingProgress(documentID: target.id, pageIndex: 0, expectedFilePath: appended.filePath))
        XCTAssertThrowsError(try service.replacePages([entries[1], entries[2]], in: reordered))
        XCTAssertEqual(db.getDocument(id: target.id)?.filePath, reordered.filePath)
        XCTAssertEqual(db.getExcerpt(id: scoped.id)?.pageIndex, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: reordered.filePath))

        let edited = try service.replacePages([entries[1], entries[0]], in: reordered)
        XCTAssertEqual(try pageLabels(edited), ["TARGET 2", "TARGET 1"])
        XCTAssertEqual(db.getAnnotation(id: ink.id)?.pageIndex, 1)
        XCTAssertNil(db.getDocumentPageText(documentID: target.id, pageIndex: 2))
    }

    @MainActor
    func testPortablePackageIncludesRequiredSourceAndExportsInVirtualOrder() async throws {
        let folder = try workFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let book = try fixture("ALPHA", in: folder, database: old)
        let other = try fixture("BETA", in: folder, database: old)
        let service = MarginVirtualPDFService(database: old)
        let combined = try service.append(service.pages(from: .init(documentID: other.id, firstPage: 1)), to: book)
        let study = StudySet(title: "Portable", documentIDs: [combined.id])
        try old.upsertStudySet(study)
        let package = folder.appendingPathComponent("study.marginpkg")
        let manifest = try MarginPackageArchive.exportPackage(studySetID: study.id, database: old,
                                                              to: package, options: .init(includeSourceDocuments: true))
        XCTAssertNotNil(manifest.bundledVirtualPDFBases?[book.id])
        XCTAssertNotNil(manifest.bundledDocuments[other.id])
        let destination = folder.appendingPathComponent("new", isDirectory: true)
        let fresh = try MarginDatabase(path: destination.appendingPathComponent("new.sqlite").path)
        let importedStudy = try MarginPackageArchive.importPackage(from: package, database: fresh)
        XCTAssertEqual(importedStudy.documentIDs, [book.id])
        let restored = try XCTUnwrap(fresh.getDocument(id: book.id))
        XCTAssertEqual(restored.virtualPDF?.pages, combined.virtualPDF?.pages)
        XCTAssertNotEqual(restored.virtualPDF?.basePDFPath, book.filePath)

        try FileManager.default.removeItem(atPath: book.filePath)
        try FileManager.default.removeItem(atPath: other.filePath)
        try FileManager.default.removeItem(atPath: restored.filePath)
        let regenerated = try MarginVirtualPDFService(database: fresh).refreshIfNeeded(restored)
        XCTAssertEqual(try pageLabels(regenerated), ["ALPHA 1", "ALPHA 2", "BETA 2"])
        let out = folder.appendingPathComponent("ordered.pdf")
        try ExportCoordinator.exportBuiltinWithReport(
            format: .annotatedPDF, studySetID: importedStudy.id, destinationURL: out, database: fresh,
            options: .init(pdfOptions: .init(includeMarginColumn: false, outputMode: .source))
        )
        XCTAssertEqual(try pageLabels(MarginDocument(title: "Export", filePath: out.path)), ["ALPHA 1", "ALPHA 2", "BETA 2"])
    }

    private func workFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func fixture(_ title: String, in folder: URL, database: MarginDatabase) throws -> MarginDocument {
        let url = folder.appendingPathComponent("\(title).pdf")
        try writePDF(["\(title) 1", "\(title) 2"], to: url)
        let doc = MarginDocument(title: title, filePath: url.path, pageCount: 2)
        try database.upsertDocument(doc)
        return doc
    }

    private func writePDF(_ labels: [String], to url: URL) throws {
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &bounds, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 17, nil)
        for label in labels {
            context.beginPDFPage(nil)
            let text = try XCTUnwrap(CFAttributedStringCreate(nil, label as CFString,
                [kCTFontAttributeName as String: font] as CFDictionary))
            context.textPosition = CGPoint(x: 30, y: 340)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func pageLabels(_ document: MarginDocument) throws -> [String] {
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: document.filePath)))
        return (0..<pdf.pageCount).map { pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }
}
