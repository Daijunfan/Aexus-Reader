import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import AexusCore
@testable import AexusUI
@testable import ReaderEngine
import MindMapCore
import MindMapCanvas
import ReviewEngine

@MainActor
final class NotebookVersionDesktopTests: XCTestCase {
    private func fixture(_ body: (URL, AexusDatabase, AexusDocument) async throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 390, height: 480)
        let writer = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        for _ in 0..<2 { writer.beginPDFPage(nil); writer.fill(CGRect(x: 30, y: 70, width: 9, height: 14)); writer.endPDFPage() }
        writer.closePDF()
        let db = try AexusDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let document = AexusDocument(title: "A. Lecture notes", filePath: pdf.path, pageCount: 2)
        try db.upsertDocument(document)
        try await body(folder, db, document)
    }

    private func window(_ host: NSView) -> NSWindow {
        let win = NSWindow(contentRect: CGRect(x: -24_000, y: -24_000, width: 1090, height: 700),
                           styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false; win.contentView = host
        return win
    }
    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }
    private func wait(_ host: NSView? = nil, file: StaticString = #filePath, line: UInt = #line,
                      _ condition: () throws -> Bool) async throws {
        for _ in 0..<350 {
            host?.layoutSubtreeIfNeeded()
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTFail("The notebook version transition did not finish", file: file, line: line)
        throw NSError(domain: "NotebookVersionTestWait", code: 1)
    }
    private func press(_ text: String, code: UInt16, flags: NSEvent.ModifierFlags,
                       in host: NSView, window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        try await wait(host, file: file, line: line) { host.performKeyEquivalent(with: key) || window.performKeyEquivalent(with: key) }
    }

    func testExternalContentIdleAndHomeSaveOnceWhileNavigationAndDisabledPreferenceDoNot() async throws {
        try await fixture { folder, db, doc in
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            let external = try AexusDatabase(path: folder.appendingPathComponent("library.sqlite").path)
            let catalog = NotebookVersionStore(database: external), owner = NotebookVersionOwner(kind: .document, id: doc.id)
            XCTAssertFalse(store.autoNotebookVersions)
            store.versionAutosave.idleDelay = .milliseconds(120)
            store.openDocument(doc); store.autoNotebookVersions = true
            await store.versionAutosave.settled()
            store.openLibrary(section: .documents)
            await store.versionAutosave.settled()
            XCTAssertTrue(try catalog.list(owner: owner).isEmpty)
            store.openDocument(doc); await store.versionAutosave.settled()
            var source = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "CLI change")
            try external.upsertExcerpt(source)
            try await self.wait { try catalog.list(owner: owner).count == 1 }
            XCTAssertEqual(try catalog.list(owner: owner).first?.reason, .idle)
            store.updateDocumentProgress(documentID: doc.id, pageIndex: 1)
            try await store.flushPendingReaderProgress()
            try await Task.sleep(for: .milliseconds(280))
            XCTAssertEqual(try catalog.list(owner: owner).count, 1)
            source.text = "Finish before returning Home"; try external.upsertExcerpt(source)
            store.openLibrary(section: .documents); await store.versionAutosave.settled()
            XCTAssertEqual(try catalog.list(owner: owner).map(\.reason), [.leave,.idle])
            store.openDocument(doc); await store.versionAutosave.settled()
            store.autoNotebookVersions = false
            source.text = "Opted out"; try external.upsertExcerpt(source)
            try await Task.sleep(for: .milliseconds(220))
            store.openLibrary(section: .documents); await store.versionAutosave.settled()
            XCTAssertEqual(try catalog.list(owner: owner).count, 2)
        }
    }

    func testHomeFlushesActualPaperTextBeforeItsTypingTimer() async throws {
        try await fixture { _, db, doc in
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            let note = try db.savePDFExtendedNote(.init(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.3, y: 0.87),
                                                         blocks: [.init(kind: .plainText, content: "Original")]))
            store.openDocument(doc)
            let host = NSHostingView(rootView: ReaderCoreSplitView(store: store)), win = self.window(host)
            defer { win.contentView = nil; win.close() }
            try await self.wait(host) { self.views(ReaderPDFNotePaper.self, in: host).contains { $0.note.id == note.id } }
            let paper = try XCTUnwrap(self.views(ReaderPDFNotePaper.self, in: host).first { $0.note.id == note.id })
            store.autoNotebookVersions = true
            await store.versionAutosave.settled()
            paper.beginDefaultEditing()
            let field = try XCTUnwrap(self.views(NSTextView.self, in: paper).first)
            field.string = "Typed immediately before Home"; field.didChangeText()
            store.openLibrary(section: .documents)
            XCTAssertTrue(store.isLibraryVisible)
            XCTAssertEqual(try db.pdfExtendedNote(id: note.id)?.blocks.first?.content, field.string)
            await store.versionAutosave.settled()
            let catalog = NotebookVersionStore(database: db)
            let owner = NotebookVersionOwner(kind: .document, id: doc.id)
            let version = try XCTUnwrap(catalog.list(owner: owner).first)
            XCTAssertEqual(version.reason, .leave)
            XCTAssertEqual(version.digest, try catalog.currentDigest(owner: owner))
            store.autoNotebookVersions = false
            XCTAssertFalse(win.isVisible)
        }
    }

    func testScopedBackupIPCFlushesLivePaperBeforeItsTypingTimerWithoutChangingWorkspace() async throws {
        try await fixture { folder, db, doc in
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            let note = try db.savePDFExtendedNote(.init(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.3, y: 0.87),
                                                         blocks: [.init(kind: .plainText, content: "On disk")]))
            store.openDocument(doc)
            let host = NSHostingView(rootView: ReaderCoreSplitView(store: store)), win = self.window(host)
            defer { win.contentView = nil; win.close() }
            try await wait(host) { self.views(ReaderPDFNotePaper.self, in: host).contains { $0.note.id == note.id } }
            let paper = try XCTUnwrap(self.views(ReaderPDFNotePaper.self, in: host).first { $0.note.id == note.id })
            paper.beginDefaultEditing()
            let text = try XCTUnwrap(self.views(NSTextView.self, in: paper).first)
            let before = store.activeRoute
            text.string = "Latest local typing"; text.didChangeText()
            XCTAssertTrue(store.handleIPCRequest(.init(action: .flushNotebookEditors, liveArgs: ["databasePath": folder.appendingPathComponent("other.sqlite").path])).ok)
            XCTAssertTrue(store.handleIPCRequest(.init(action: .flushNotebookEditors, studySetID: "other-study", liveArgs: ["databasePath": db.databasePath])).ok)
            XCTAssertEqual(try db.pdfExtendedNote(id: note.id)?.blocks.first?.content, "On disk")
            XCTAssertTrue(store.handleIPCRequest(.init(action: .flushNotebookEditors, liveArgs: ["databasePath": db.databasePath])).ok)
            XCTAssertEqual(try db.pdfExtendedNote(id: note.id)?.blocks.first?.content, text.string)
            let url = folder.appendingPathComponent("latest.aexusbackup")
            _ = try AexusLibraryArchive.export(database: db, mode: .full, to: url)
            let recovered = folder.appendingPathComponent("fresh")
            _ = try AexusLibraryArchive.restoreNew(from: url, to: recovered)
            let other = try AexusDatabase(path: recovered.appendingPathComponent("library.sqlite").path)
            XCTAssertEqual(try other.pdfExtendedNote(id: note.id)?.blocks.first?.content, "Latest local typing")
            XCTAssertEqual(store.activeRoute, before); XCTAssertFalse(win.isVisible)
        }
    }

    func testNativeLibrarySelectSavePreviewRestoreAndDeleteByOwner() async throws {
        try await fixture { _, db, doc in
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            let owner = NotebookVersionOwner(kind: .document, id: doc.id)
            let catalog = NotebookVersionStore(database: db)
            store.openLibrary(section: .documents)
            var excerpt = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "First wording")
            try db.upsertExcerpt(excerpt)
            let host = NSHostingView(rootView: MainLibraryShellView(store: store)), win = self.window(host)
            defer { win.contentView = nil; win.close() }
            try await self.press("4", code: 21, flags: .command, in: host, window: win)
            try await self.press("a", code: 0, flags: [.command,.option], in: host, window: win)
            XCTAssertTrue(store.autoNotebookVersions)
            try await self.press("a", code: 0, flags: [.command,.option], in: host, window: win)
            XCTAssertFalse(store.autoNotebookVersions)
            try await self.press("i", code: 34, flags: .command, in: host, window: win)
            try await self.press("s", code: 1, flags: .command, in: host, window: win)
            try await self.wait(host) { try catalog.list(owner: owner).count == 1 }
            let original = try XCTUnwrap(catalog.list(owner: owner).first)
            excerpt.text = "Second wording"; try db.upsertExcerpt(excerpt)
            try await self.press("s", code: 1, flags: .command, in: host, window: win)
            try await self.wait(host) { try catalog.list(owner: owner).count == 2 && self.views(NSTableView.self, in: host).contains { $0.numberOfRows == 2 } }
            let timeline = try XCTUnwrap(self.views(NSTableView.self, in: host).first { $0.numberOfRows == 2 })
            win.makeFirstResponder(timeline)
            timeline.selectRowIndexes([1], byExtendingSelection: false)
            try await self.press("\r", code: 36, flags: .command, in: host, window: win)
            if let path = ProcessInfo.processInfo.environment["AEXUS_VERSION_DESKTOP_SNAPSHOT_PATH"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            excerpt.text = "Changed after preview"; try db.upsertExcerpt(excerpt)
            try await self.press("\r", code: 36, flags: [], in: host, window: win)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(db.getExcerpt(id: excerpt.id)?.text, excerpt.text)
            XCTAssertEqual(try catalog.list(owner: owner).count, 2)
            try await self.press("\r", code: 36, flags: .command, in: host, window: win)
            try await self.press("\r", code: 36, flags: [], in: host, window: win)
            try await self.wait(host) { db.getExcerpt(id: excerpt.id)?.text == "First wording" }
            let checkpoints = try catalog.list(owner: owner)
            XCTAssertEqual(checkpoints.filter { $0.reason == .beforeRestore }.count, 1)
            XCTAssertEqual(try catalog.preview(id: original.id).records.modified, 0)
            try await self.wait(host) { timeline.numberOfRows == 3 }
            timeline.selectRowIndexes([0,2], byExtendingSelection: false)
            try await self.press(String(KeyEquivalent.delete.character), code: 51, flags: .command, in: host, window: win)
            try await self.press("\r", code: 36, flags: [], in: host, window: win)
            try await self.wait(host) { try catalog.list(owner: owner).count == 1 }
            XCTAssertEqual(db.getExcerpt(id: excerpt.id)?.text, "First wording")
            XCTAssertGreaterThan(try catalog.usage(owner: owner).physicalBytes, 0)
            try await self.wait(host) { timeline.numberOfRows == 1 }
            timeline.selectRowIndexes([0], byExtendingSelection: false)
            try await self.press(String(KeyEquivalent.delete.character), code: 51, flags: .command, in: host, window: win)
            try await self.press("\r", code: 36, flags: [], in: host, window: win)
            try await self.wait(host) { try catalog.list(owner: owner).isEmpty }
            XCTAssertEqual(try catalog.usage(owner: owner).physicalBytes, 0)
            XCTAssertEqual(db.getExcerpt(id: excerpt.id)?.text, "First wording")
            XCTAssertFalse(win.isVisible)
        }
    }

    func testExternalStudyRestoreRefreshesTheMountedNativeCanvasAndProtectsTheOtherOwner() async throws {
        try await fixture { folder, db, doc in
            let study = StudySet(title: "Study", documentIDs: [doc.id], viewMode: .mindMapOnly)
            let other = StudySet(title: "Other", documentIDs: [doc.id])
            try db.upsertStudySet(study); try db.upsertStudySet(other)
            let privateExcerpt = Excerpt(studySetID: other.id, documentID: doc.id, pageIndex: 0, text: "Other owner's entry")
            try db.upsertExcerpt(privateExcerpt)
            let old = Topic(title: "Original chapter")
            let book = Workbook(sheets: [.init(title: "Sheet", root: old)])
            let revision = try XCTUnwrap(db.saveStudyMindMap(id: study.id, payload: try JSONEncoder().encode(book), expectedRevision: nil))
            let owner = NotebookVersionOwner(kind: .study, id: study.id)
            let external = try AexusDatabase(path: folder.appendingPathComponent("library.sqlite").path)
            let catalog = NotebookVersionStore(database: external)
            let saved = try catalog.save(owner: owner, reason: .manual, label: "First")
            var updated = book
            updated.sheets[0].root.title = "Changed before the restore"
            try StudyMindMapMigration.saveCommandWorkbook(updated, studyID: study.id, expectedRevision: revision, database: external)
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            store.openStudySet(study)
            let host = NSHostingView(rootView: StudyMindMapWorkspace(store: store, study: study)), win = self.window(host)
            defer { win.contentView = nil; win.close() }
            try await self.wait(host) { self.views(MapCanvas.self, in: host).first?.store?.sheet.root.title == "Changed before the restore" }
            let canvas = try XCTUnwrap(self.views(MapCanvas.self, in: host).first?.store)
            let current = try catalog.preview(id: saved.id).currentDigest
            _ = try await Task.detached { try catalog.restore(id: saved.id, expectedCurrent: current) }.value
            try await self.wait(host) { canvas.sheet.root.title == "Original chapter" }
            XCTAssertEqual(db.getExcerpt(id: privateExcerpt.id)?.text, privateExcerpt.text)
            XCTAssertFalse(win.isVisible)
        }
    }

    func testShelfDocumentAndStudyMenusDispatchFullOrNotesOnlyAndKeepOtherFormats() async throws {
        try await fixture { _, db, doc in
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            let study = StudySet(title: "Study", documentIDs: [doc.id])
            try db.upsertStudySet(study)
            let documentMenu = LibraryPopoverMenuSections.documentSections(store: store, document: doc, onOpen: {},
                onCreateStudySet: {}, onQuickInfo: {}, onRename: {}, onEditTags: {}, onDirectDelete: {})
            let studyMenu = LibraryPopoverMenuSections.studySetSections(store: store, studySet: study, onOpen: {},
                onStartReview: {}, onAttachDocuments: {}, onQuickInfo: {}, onRename: {}, onEditTags: {}, onDirectDelete: {})
            for (prefix, sections, contextItems) in [
                ("doc.export", documentMenu, LibraryPopoverMenuSections.documentExportItems(doc, store: store)),
                ("ss.export", studyMenu, LibraryPopoverMenuSections.studyExportItems(study, store: store))
            ] {
                let export = try XCTUnwrap(sections.flatMap(\.items).first { $0.id == prefix })
                let popover = try XCTUnwrap(export.children).flatMap(\.items)
                XCTAssertEqual(popover.map(\.id), contextItems.map(\.id))
                XCTAssertEqual(Set(contextItems.map(\.id)).count, ExportFormatKind.allCases.count + 1)
                var events: [(ExportFormatKind, Bool?)] = []
                let actions = LibraryPopoverMenuSections.notebookExportItems(prefix: prefix, title: "测试", formats: ExportFormatKind.allCases) {
                    events.append(($0,$1))
                }
                for item in actions { item.action?() }
                XCTAssertEqual(events.filter { $0.0 == .openStudyPkg }.compactMap { $0.1 }, [true,false])
                XCTAssertTrue(events.filter { $0.0 != .openStudyPkg }.allSatisfy { $0.1 == nil })
                XCTAssertEqual(events.map { $0.0 }.filter { $0 != .openStudyPkg }, ExportFormatKind.allCases.filter { $0 != .openStudyPkg })
            }
            var nonPDF = doc; nonPDF.format = .markdown
            let formats = LibraryPopoverMenuSections.documentExportItems(nonPDF, store: store)
            XCTAssertFalse(formats.contains { $0.id == "doc.export." + ExportFormatKind.annotatedPDF.rawValue })
            XCTAssertTrue(formats.contains { $0.id == "doc.export.backup.full" })
        }
    }

    func testNativeSecondaryClickExportSubmenuContainsAndDispatchesBothBackupModes() async throws {
        try await fixture { folder, db, doc in
            let study = StudySet(title: "Mac secondary click", documentIDs: [doc.id])
            try db.upsertStudySet(study)
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            @MainActor func submenu<V: View>(_ content: V, title: String, in hostWindow: inout NSWindow?) async throws -> NSMenu {
                let host = NSHostingView(rootView: content)
                let win = self.window(host)
                hostWindow = win
                for _ in 0..<12 {
                    host.layoutSubtreeIfNeeded()
                    let point = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: host.convert(point, to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    var view: NSView? = host.hitTest(host.convert(point, to: host.superview)) ?? host
                    while let candidate = view {
                        if let menu = candidate.menu(for: event), let child = menu.items.first(where: { $0.title == title })?.submenu {
                            child.update()
                            return child
                        }
                        view = candidate.superview
                    }
                    try await Task.sleep(for: .milliseconds(15))
                }
                return try XCTUnwrap(Optional<NSMenu>.none, "Missing real NSMenu child: " + title)
            }
            var windows: [NSWindow] = []
            defer { for win in windows { win.contentView = nil; win.close() } }
            let stats = LibraryStudySetStats(nodeCount: 0, excerptCount: 0, flashcardCount: 0, dueCount: 0)
            for (view, title, expected) in [
                (AnyView(LibraryDocumentGridCard(store: store, document: doc, cardCount: 0, folderName: nil, isBatchMode: false,
                    isSelected: false, onSelect: { _ in }, onOpen: {}, onCreateStudySetFromDoc: {}, onRename: {}, onEditTags: {})
                    .frame(width: 260, height: 240)), "导出文档备份…", LibraryPopoverMenuSections.documentExportItems(doc, store: store)),
                (AnyView(LibraryStudySetGridCard(store: store, studySet: study, linkedDocs: [doc], stats: stats, folderName: nil,
                    isBatchMode: false, isSelected: false, onSelect: { _ in }, onOpen: {}, onStartReview: {}, onAttachDocuments: {},
                    onRename: {}, onEditTags: {}).frame(width: 260, height: 240)), "导出学习集备份…", LibraryPopoverMenuSections.studyExportItems(study, store: store))
            ] {
                var win: NSWindow?
                defer { if let win { windows.append(win) } }
                let native = try await submenu(view, title: title, in: &win)
                XCTAssertEqual(native.items.map(\.title), expected.map(\.title))
                XCTAssertFalse(try XCTUnwrap(win).isVisible)
            }
            var written: [URL] = []
            var failure: Error?
            let actions = LibraryPopoverMenuSections.notebookExportItems(prefix: "doc.export", title: "文档", formats: [.openStudyPkg]) { kind, full in
                var options = ExportRequestOptions()
                options.packageOptions.includeSourceDocuments = full == true
                options.packageOptions.includeVersionHistory = full == true
                let dst = folder.appendingPathComponent(full == true ? "with-source.marginpkg" : "notes.marginpkg")
                do {
                    written.append(try LibraryImportExportCoordinator.performDocumentExport(format: kind, document: doc, destinationURL: dst,
                                                                                             database: db, options: options))
                } catch { failure = error }
            }
            let probe = Text("Source").frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                .contextMenu { LibraryNativeExportMenu(title: "备份", items: actions) }
            var win: NSWindow?
            defer { if let win { windows.append(win) } }
            let native = try await submenu(probe, title: "备份", in: &win)
            native.performActionForItem(at: 0); native.performActionForItem(at: 1)
            XCTAssertNil(failure)
            XCTAssertEqual(written.count, 2)
            for url in written { XCTAssertTrue(try Data(contentsOf: url).starts(with: [0x50,0x4b])) }
        }
    }

    func testManifestedDirectoryUsesValidatedImportOnceAndBareStudyDirectoryStillImports() async throws {
        try await fixture { folder, source, _ in
            let study = StudySet(title: "Archived study")
            try source.upsertStudySet(study)
            let node = MindMapNode(studySetID: study.id, title: "Index card")
            try source.upsertNode(node)
            let good = folder.appendingPathComponent("complete.marginpkg")
            _ = try AexusPackageArchive.exportPackage(studySetID: study.id, database: source, to: good,
                                                      options: .init(exportAsDirectoryBundle: true, includeVersionHistory: false))
            let damaged = folder.appendingPathComponent("damaged.marginpkg")
            try FileManager.default.copyItem(at: good, to: damaged)
            let payload = damaged.appendingPathComponent("studyset.json")
            var changedBytes = try Data(contentsOf: payload)
            changedBytes.append(0x0A) // The file still decodes as JSON but no longer matches its published digest.
            try changedBytes.write(to: payload)
            let destinationFolder = folder.appendingPathComponent("imported")
            try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
            let destination = try AexusDatabase(path: destinationFolder.appendingPathComponent("library.sqlite").path)
            let existing = StudySet(title: "Existing")
            try destination.upsertStudySet(existing)
            let keep = MindMapNode(studySetID: existing.id, title: "Retain")
            try destination.upsertNode(keep)
            let bucket = CategoryFolder(name: "Restored")
            try destination.upsertFolder(bucket)
            let store = AexusWorkspaceStore(database: destination, preferencePersistencePolicy: .synchronous)
            let studies = destination.listStudySets(includeTrashed: true), cards = destination.listNodes(studySetID: existing.id)
            let documents = destination.listDocuments(includeTrashed: true)
            XCTAssertNil(LibraryImportExportCoordinator.importNotebookPackage(from: damaged, intoFolderID: bucket.id, store: store))
            XCTAssertEqual(destination.listStudySets(includeTrashed: true), studies)
            XCTAssertEqual(destination.listDocuments(includeTrashed: true), documents)
            XCTAssertEqual(destination.listNodes(studySetID: existing.id), cards)
            XCTAssertTrue(destination.listNodes(studySetID: study.id).isEmpty)
            XCTAssertTrue(store.toastMessage?.contains("失败") == true)
            let restored = try XCTUnwrap(LibraryImportExportCoordinator.importStudySetPackage(from: good, intoFolderID: bucket.id, store: store))
            XCTAssertEqual(restored.folderID, bucket.id)
            XCTAssertEqual(destination.getNode(id: node.id)?.title, node.title)
            let bare = folder.appendingPathComponent("legacy.marginpkg")
            try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: good.appendingPathComponent("studyset.json"), to: bare.appendingPathComponent("studyset.json"))
            XCTAssertNotNil(LibraryImportExportCoordinator.importStudySetPackage(from: bare, intoFolderID: bucket.id, store: store))
        }
    }

    func testMissingMediaMessageAndRestoreGateFollowTheAvailableHistoricalBytes() async throws {
        try await fixture { folder, db, doc in
            let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9WBPk4sAAAAASUVORK5CYII="))
            let file = folder.appendingPathComponent("photo.png"); try png.write(to: file)
            let managed = try PDFExtendedNote.importImage(at: file, into: db.mediaDirectoryURL)
            var entry = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "Caption", imagePath: managed)
            try db.upsertExcerpt(entry)
            let owner = NotebookVersionOwner(kind: .document, id: doc.id), catalog = NotebookVersionStore(database: db)
            let saved = try catalog.save(owner: owner)
            try FileManager.default.removeItem(atPath: managed)
            entry.commentText = "Changed"
            entry.imagePath = folder.appendingPathComponent("never-saved.png").path
            try db.upsertExcerpt(entry)
            let unavailable = try catalog.preview(id: saved.id)
            XCTAssertEqual(unavailable.unrecoverableCurrentAssets.count, 1)
            XCTAssertTrue(NotebookVersionBrowser.mediaNotice(unavailable).contains("补回"))
            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            store.openDocument(doc)
            let host = NSHostingView(rootView: NotebookVersionBrowser(store: store, owner: owner, close: {}))
            let win = self.window(host)
            defer { win.contentView = nil; win.close() }
            try await self.wait(host) { self.views(NSTableView.self, in: host).contains { $0.numberOfRows == 1 } }
            try await Task.sleep(for: .milliseconds(220))
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 1, windowNumber: win.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
            XCTAssertFalse(host.performKeyEquivalent(with: key) || win.performKeyEquivalent(with: key))
            entry.imagePath = managed
            try db.upsertExcerpt(entry)
            let recoverable = try catalog.preview(id: saved.id)
            XCTAssertEqual(recoverable.missingCurrentAssets.count, 1)
            XCTAssertTrue(recoverable.unrecoverableCurrentAssets.isEmpty)
            XCTAssertTrue(NotebookVersionBrowser.mediaNotice(recoverable).contains("取回"))
            try await self.press("\r", code: 36, flags: .command, in: host, window: win)
            try await self.press("\r", code: 36, flags: [], in: host, window: win)
            try await self.wait(host) { db.getExcerpt(id: entry.id)?.commentText == nil }
            let recovered = try XCTUnwrap(db.getExcerpt(id: entry.id)?.imagePath)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: recovered)), png)
            XCTAssertFalse(win.isVisible)
        }
    }
}
