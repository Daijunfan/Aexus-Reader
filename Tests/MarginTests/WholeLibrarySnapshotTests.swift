import CoreGraphics
import Foundation
import MarginCore
import PDFKit
import SQLite3
import XCTest
import XmindCore

final class WholeLibrarySnapshotTests: XCTestCase {
    func testCommittedWALImageIsExclusiveAndUnknownTablesSurvive() throws {
        try environment { root, db in
            let writer = try SQLiteFile(db.databasePath)
            try writer.exec("PRAGMA wal_autocheckpoint=0; CREATE TABLE future_extension(id INTEGER PRIMARY KEY, value TEXT); INSERT INTO future_extension VALUES(1,'committed');")
            try writer.exec("BEGIN IMMEDIATE; INSERT INTO future_extension VALUES(2,'not committed');")
            defer { try? writer.exec("ROLLBACK") }
            let work = root.appendingPathComponent("capture")
            let captured = try MarginWholeLibraryBackup.capture(database: db, mode: .notesOnly, in: work)
            XCTAssertTrue(FileManager.default.fileExists(atPath: db.databasePath + "-wal"))
            try MarginWholeLibraryBackup.validateCapture(databaseAt: captured.databaseURL, inventory: captured.inventory)
            let copied = try SQLiteFile(captured.databaseURL.path, readOnly: true)
            XCTAssertEqual(try copied.strings("SELECT value FROM future_extension ORDER BY id"), ["committed"])
            XCTAssertEqual(try copied.strings("PRAGMA journal_mode"), ["delete"])
            let bytes = try Data(contentsOf: captured.databaseURL)
            XCTAssertThrowsError(try MarginWholeLibraryBackup.capture(database: db, mode: .full, in: work))
            XCTAssertEqual(try Data(contentsOf: captured.databaseURL), bytes)
            XCTAssertThrowsError(try MarginWholeLibraryBackup.validateCapture(databaseAt: URL(fileURLWithPath: db.databasePath), inventory: captured.inventory))
        }
    }

    func testFourModesRelocateAuthoredMediaTrashAndDocumentPackages() throws {
        try environment { root, db in
            let external = root.appendingPathComponent("Inputs", isDirectory: true)
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
            let id = UUID().uuidString
            let original = external.appendingPathComponent("Notes.pages", isDirectory: true)
            try FileManager.default.createDirectory(at: original.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            try Data("editable iWork bytes".utf8).write(to: original.appendingPathComponent("index.xml"))
            let reading = db.managedDocumentsDirectory.appendingPathComponent(id).appendingPathComponent("rendered.pdf")
            try FileManager.default.createDirectory(at: reading.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pdf(reading)
            let doc = MarginDocument(id: id, title: "Selected", filePath: reading.path, format: .pdf, originalFilePath: original.path)
            try db.upsertDocument(doc)
            let otherURL = external.appendingPathComponent("Notebook.pdf")
            try pdf(otherURL)
            var other = MarginDocument(title: "Standalone", filePath: otherURL.path)
            other.isTrashed = true
            try db.upsertDocument(other)
            let set = StudySet(title: "Study", documentIDs: [doc.id])
            try db.upsertStudySet(set)
            let picture = external.appendingPathComponent("note picture.png")
            let pixels = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aI20AAAAASUVORK5CYII=")!
            try pixels.write(to: picture)
            let ex = Excerpt(studySetID: set.id, documentID: doc.id, pageIndex: 0, text: picture.path, imagePath: picture.path)
            try db.upsertExcerpt(ex)
            let local = Excerpt(studySetID: "", documentID: other.id, pageIndex: 0, text: "Private document note")
            try db.upsertExcerpt(local)
            let node = MindMapNode(studySetID: set.id,title: "Node", excerptID: ex.id, imagePath: picture.path,
                                   comments:[.init(kind:.image,content:"Annotation",imagePath:picture.path)])
            try db.upsertNode(node)
            let paper = try db.savePDFExtendedNote(.init(documentID: doc.id, studySetID: set.id, pageIndex: 0, anchor: .init(x:0.3,y:0.4),
                                                         blocks:[.init(kind:.image, imagePath:picture.path)]))
            var topic = Topic(title:"Canvas")
            topic.image = pixels
            topic.extras["aexus.margin.nodeDetails"] = .object(["imagePath":.string(picture.path)])
            var native = Workbook(sheets:[.init(root:topic)])
            native.resources["resources/attachment.txt"] = Data("embedded".utf8)
            _ = try db.saveStudyMindMap(id: set.id, payload: JSONEncoder().encode(native), expectedRevision:nil)
            try db.setSettingChecked("unknown setting", forKey:"future.preference")
            let version = try NotebookVersionStore(database: db).save(owner:.init(kind:.study,id:set.id),reason:.manual,label:"Before portability")

            for mode in LibraryBackupMode.allCases {
                let captured = try MarginWholeLibraryBackup.capture(database:db,mode:mode,in:root.appendingPathComponent("stage-"+mode.rawValue))
                XCTAssertEqual(captured.inventory.counts["documents"],2)
                XCTAssertEqual(captured.inventory.counts["trashedDocuments"],1)
                XCTAssertEqual(captured.inventory.counts["studySets"],1)
                let history = mode == .full || mode == .notesAndHistory
                XCTAssertEqual(captured.inventory.counts["versions"],history ? 1 : 0)
                let selected = mode == .full || mode == .studyDocuments
                XCTAssertEqual(Set(captured.inventory.sourceDocumentIDs),mode == .full ? [doc.id,other.id] : selected ? [doc.id] : [])
                XCTAssertTrue(captured.inventory.files.allSatisfy { MarginWholeLibraryBackup.isValidRelativePath($0.relativePath) })
                XCTAssertEqual(captured.inventory.files.contains { $0.isDirectory && $0.kind == .document },selected)
                if !selected { XCTAssertTrue(captured.inventory.files.allSatisfy { $0.kind == .media }) }
                let raw = try SQLiteFile(captured.databaseURL.path,readOnly:true)
                XCTAssertEqual(try raw.strings("SELECT file_path FROM documents WHERE id='\(doc.id)'").first?.hasPrefix("aexus-library:/"),true)
                let moved = root.appendingPathComponent("destination-"+mode.rawValue)
                let restored = try publish(captured,to:moved)
                let restoredDoc=try XCTUnwrap(restored.getDocument(id:doc.id))
                XCTAssertTrue(restoredDoc.filePath.hasPrefix(moved.path+"/"))
                XCTAssertEqual(FileManager.default.fileExists(atPath:restoredDoc.filePath),selected)
                if selected {
                    XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:restoredDoc.filePath)), try Data(contentsOf:reading))
                    let pkg=URL(fileURLWithPath:try XCTUnwrap(restoredDoc.originalFilePath))
                    XCTAssertEqual(try Data(contentsOf:pkg.appendingPathComponent("index.xml")), Data("editable iWork bytes".utf8))
                    XCTAssertTrue(FileManager.default.fileExists(atPath:pkg.appendingPathComponent("Empty").path))
                }
                let restoredExcerpt=try XCTUnwrap(restored.getExcerpt(id:ex.id))
                let newImage=try XCTUnwrap(restoredExcerpt.imagePath)
                XCTAssertTrue(newImage.hasPrefix(moved.path+"/Media/"))
                XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:newImage)),pixels)
                XCTAssertEqual(restoredExcerpt.text,picture.path) // Literal user text is never rewritten.
                XCTAssertEqual(restored.getNode(id:node.id)?.comments.first?.imagePath,newImage)
                XCTAssertEqual(try restored.pdfExtendedNote(id:paper.id)?.blocks.first?.imagePath,newImage)
                let book=try StudyXmindMigration.decodeWorkbook(XCTUnwrap(restored.studyMindMap(id:set.id)).payload)
                XCTAssertEqual(book.resources,native.resources)
                XCTAssertEqual(book.sheets[0].root.extras["aexus.margin.nodeDetails"],.object(["imagePath":.string(newImage)]))
                XCTAssertEqual(try NotebookVersionStore(database:restored).list(owner:.init(kind:.study,id:set.id)).map(\.id), history ? [version.id] : [])
                XCTAssertEqual(restored.getSetting(forKey:"future.preference"),"unknown setting")
                XCTAssertEqual(restored.getDocument(id:other.id)?.isTrashed,true)
                XCTAssertEqual(restored.getExcerpt(id:local.id)?.text,local.text)
                XCTAssertEqual(db.getDocument(id:doc.id)?.filePath,reading.path)
                XCTAssertEqual(db.getExcerpt(id:ex.id)?.imagePath,picture.path)
            }
        }
    }

    func testOnlyHistoricalExternalSourceSurvivesFullRestoreAndScopedRebase() throws {
        try environment { root, db in
            let sourceURL = root.appendingPathComponent("Old External Source.pdf")
            try pdf(sourceURL)
            let source = MarginDocument(title:"Past PDF",filePath:sourceURL.path)
            try db.upsertDocument(source)
            let stored = try NotebookVersionStore(database:db).save(owner:.init(kind:.document,id:source.id),reason:.manual,label:"Historical")
            try db.deleteDocumentPermanently(id:source.id)
            XCTAssertNil(db.getDocument(id:source.id))
            let full = try MarginWholeLibraryBackup.capture(database:db,mode:.full,in:root.appendingPathComponent("full"))
            XCTAssertEqual(full.inventory.sourceDocumentIDs,[source.id])
            let activeRoot = root.appendingPathComponent("replaced")
            let retained = activeRoot.appendingPathComponent("ManagedDocuments/Kept Backup",isDirectory:true)
            try copyFiles(full,to:retained)
            let stagedDB = retained.appendingPathComponent("library.sqlite")
            try FileManager.default.copyItem(at:full.databaseURL,to:stagedDB)
            try MarginWholeLibraryBackup.relocate(databaseAt:stagedDB,inventory:full.inventory,to:retained)
            try MarginWholeLibraryBackup.rebaseForActiveRestore(databaseAt:stagedDB,from:retained,to:activeRoot)
            XCTAssertThrowsError(try MarginWholeLibraryBackup.rebaseForActiveRestore(databaseAt:stagedDB,from:retained,to:activeRoot))
            let finalDB = activeRoot.appendingPathComponent("main.sqlite")
            try FileManager.default.copyItem(at:stagedDB,to:finalDB)
            try FileManager.default.removeItem(at:sourceURL)
            let active = try MarginDatabase(path:finalDB.path)
            let history = NotebookVersionStore(database:active)
            _ = try history.restore(id:stored.id)
            let recovered = try XCTUnwrap(active.getDocument(id:source.id))
            XCTAssertTrue(recovered.filePath.hasPrefix(retained.path+"/"))
            XCTAssertEqual(PDFDocument(url:URL(fileURLWithPath:recovered.filePath))?.pageCount,1)

            // History-without-sources must remain usable for backup even when the old physical file is unavailable.
            let reduced = try MarginWholeLibraryBackup.capture(database:db,mode:.notesAndHistory,in:root.appendingPathComponent("reduced"))
            XCTAssertEqual(reduced.inventory.omittedSourceDocumentIDs,[source.id])
            XCTAssertTrue(reduced.inventory.files.isEmpty)
            XCTAssertEqual(reduced.inventory.counts["versions"],1)
        }
    }

    func testManifestCollisionAndMissingRequiredMediaDoNotModifyInputOrExistingStage() throws {
        try environment { root, db in
            let work = root.appendingPathComponent("stage")
            try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
            let guardFile = work.appendingPathComponent("library.sqlite")
            try Data("existing".utf8).write(to:guardFile)
            XCTAssertThrowsError(try MarginWholeLibraryBackup.capture(database:db,mode:.full,in:work))
            XCTAssertEqual(try Data(contentsOf:guardFile),Data("existing".utf8))
            let doc=MarginDocument(title:"Dangling",filePath:root.appendingPathComponent("old.pdf").path)
            try db.upsertDocument(doc)
            let ex=Excerpt(studySetID:"",documentID:doc.id,pageIndex:0,text:"Missing image",imagePath:root.appendingPathComponent("absent.png").path)
            try db.upsertExcerpt(ex)
            let next=root.appendingPathComponent("new-stage")
            XCTAssertThrowsError(try MarginWholeLibraryBackup.capture(database:db,mode:.notesOnly,in:next))
            XCTAssertFalse(FileManager.default.fileExists(atPath:next.appendingPathComponent("library.sqlite").path))
            XCTAssertEqual(db.getExcerpt(id:ex.id)?.imagePath,ex.imagePath)
            XCTAssertFalse(MarginWholeLibraryBackup.isValidRelativePath("Media/../secrets"))
            XCTAssertFalse(MarginWholeLibraryBackup.isValidRelativePath("ManagedDocuments/a\\b"))
        }
    }

    private func environment(_ run: (URL,MarginDatabase) throws -> Void) throws {
        let work=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:work) }
        let db=try MarginDatabase(path:work.appendingPathComponent("live/library.sqlite").path)
        try run(work,db)
    }
    private func pdf(_ url: URL) throws {
        var box=CGRect(x:0,y:0,width:180,height:280)
        let ctx=try XCTUnwrap(CGContext(url as CFURL,mediaBox:&box,nil))
        ctx.beginPDFPage(nil);ctx.stroke(CGRect(x:10,y:15,width:30,height:34));ctx.endPDFPage();ctx.closePDF()
    }
    private func copyFiles(_ capture: LibraryBackupCapture,to root: URL) throws {
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        for entry in capture.inventory.files {
            let output=root.appendingPathComponent(entry.relativePath)
            try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
            try FileManager.default.copyItem(at:XCTUnwrap(capture.sources[entry.relativePath]),to:output)
        }
    }
    private func publish(_ capture: LibraryBackupCapture,to root:URL) throws -> MarginDatabase {
        try copyFiles(capture,to:root)
        let path=root.appendingPathComponent("renamed.sqlite")
        try FileManager.default.copyItem(at:capture.databaseURL,to:path)
        try MarginWholeLibraryBackup.relocate(databaseAt:path,inventory:capture.inventory,to:root)
        return try MarginDatabase(path:path.path)
    }
}

private final class SQLiteFile {
    private let db:OpaquePointer
    init(_ path:String,readOnly:Bool=false) throws {
        var value:OpaquePointer?
        guard sqlite3_open_v2(path,&value,readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE,nil)==SQLITE_OK,let value else { throw XCTestError(.failureWhileWaiting) }
        db=value
    }
    deinit { sqlite3_close(db) }
    func exec(_ sql:String)throws {
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else { throw NSError(domain:"SQLite",code:Int(sqlite3_errcode(db)),userInfo:[NSLocalizedDescriptionKey:String(cString:sqlite3_errmsg(db))]) }
    }
    func strings(_ sql:String)throws->[String] {
        var s:OpaquePointer?;guard sqlite3_prepare_v2(db,sql,-1,&s,nil)==SQLITE_OK,let s else { throw XCTestError(.failureWhileWaiting) }
        defer { sqlite3_finalize(s) }
        var values:[String]=[];while sqlite3_step(s)==SQLITE_ROW { values.append(String(cString:sqlite3_column_text(s,0))) };return values
    }
}
