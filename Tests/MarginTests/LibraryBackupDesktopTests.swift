import AppKit
import PDFKit
import Darwin
import SwiftUI
import XCTest
import MarginCore
@testable import MarginUI
@testable import ReviewEngine

@MainActor
final class LibraryBackupDesktopTests: XCTestCase {
    private struct Library {
        let root: URL
        let db: MarginDatabase
        let store: MarginWorkspaceStore
        let primary: MarginDocument
        let secondary: MarginDocument
        let study: StudySet
        let excerpt: Excerpt
    }
    private func fixture(_ body: (Library) async throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let live = root.appendingPathComponent("live")
        let input = root.appendingPathComponent("input")
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func makePDF(_ title: String, width: CGFloat) throws -> URL {
            let file = input.appendingPathComponent(title + ".pdf")
            var box = CGRect(x: 0, y: 0, width: width, height: 430)
            let c = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
            c.beginPDFPage(nil); c.fill(CGRect(x: 34, y: 73, width: width * 0.42, height: 12)); c.endPDFPage(); c.closePDF()
            return file
        }
        let a = MarginDocument(title: "文章", filePath: try makePDF("Reading", width: 300).path)
        let b = MarginDocument(title: "附录", filePath: try makePDF("Appendix", width: 390).path)
        let db = try MarginDatabase(path: live.appendingPathComponent("library.sqlite").path)
        try db.upsertDocument(a); try db.upsertDocument(b)
        let study = StudySet(title: "课程笔记", documentIDs: [a.id])
        try db.upsertStudySet(study)
        let e = Excerpt(studySetID: study.id, documentID: a.id, pageIndex: 0, text: "归档时的原文")
        try db.upsertExcerpt(e)
        _ = try NotebookVersionStore(database: db).save(owner: .init(kind: .study, id: study.id), reason: .manual, label: "第一版")
        try await body(.init(root: root, db: db,
            store: MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous),
            primary: a, secondary: b, study: study, excerpt: e))
    }
    private func window(_ host: NSView, width: CGFloat = 1180, height: CGFloat = 790) -> NSWindow {
        let w = NSWindow(contentRect: CGRect(x: -24_000, y: -24_000, width: width, height: height),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = host
        return w
    }
    private func sameLocation(_ first: String?, _ second: String) -> Bool {
        guard let first else { return false }
        var a = stat(), b = stat()
        return stat(first, &a) == 0 && stat(second, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }
    private func capture(_ host: NSView, suffix: String = "") async throws {
        guard let path = ProcessInfo.processInfo.environment["AEXUS_LIBRARY_BACKUP_UI_SNAPSHOT"] else { return }
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let base = URL(fileURLWithPath: path).deletingPathExtension()
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: base.path + suffix + ".png"))
    }
    private func wait(_ host: NSView, file: StaticString = #filePath, line: UInt = #line,
                      _ condition: () throws -> Bool) async throws {
        for _ in 0..<320 {
            host.layoutSubtreeIfNeeded()
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        XCTFail("The local backup workspace did not reach the requested state", file: file, line: line)
        throw NSError(domain: "LibraryBackupDesktopTest", code: 1)
    }
    private func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, host: NSView, win: NSWindow,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        try await wait(host, file: file, line: line) { host.performKeyEquivalent(with: key) || win.performKeyEquivalent(with: key) }
    }

    func testNativeSidebarExportsThreeModesAndFinderInspectsBeforeRestoringIntoANewLibrary() async throws {
        try await fixture { library in
            var launches: [MarginLibraryInstanceLaunch] = []
            let model = LibraryBackupWorkspaceModel(store: library.store, launchLibrary: { launches.append($0) })
            library.store.openLibrary(section: .documents)
            let host = NSHostingView(rootView: MainLibraryShellView(store: library.store, backupSession: model))
            let win = self.window(host)
            defer { win.contentView = nil; win.close() }
            try await self.press("4", 21, .command, host: host, win: win)
            XCTAssertEqual(library.store.libraryUtilitySection, .versions)
            try await self.press("5", 23, .command, host: host, win: win)
            XCTAssertEqual(library.store.libraryUtilitySection, .backups)
            for (mode, n, omitted) in [(LibraryBackupMode.notesOnly,0,2),(.studyDocuments,1,1),(.full,2,0)] {
                model.mode = mode
                model.exportPath = library.root.appendingPathComponent(mode.rawValue + ".aexusbackup").path
                try await self.press("\r", 36, [], host: host, win: win)
                try await self.wait(host) { !model.busy && (model.result?.mode == mode || !model.error.isEmpty) }
                XCTAssertEqual(model.error, "")
                let report = try XCTUnwrap(model.result)
                XCTAssertEqual(report.sourceDocumentCount, n)
                XCTAssertEqual(report.omittedSourceDocumentCount, omitted)
                XCTAssertEqual(report.counts["documents"], 2)
                XCTAssertEqual(report.counts["versions"] ?? 0, mode == .full ? 1 : 0)
            }
            let package = library.root.appendingPathComponent("full.aexusbackup")
            library.store.openDocument(library.primary)
            library.store.inspectLibraryBackup(at: package)
            XCTAssertTrue(library.store.isLibraryVisible)
            try await self.wait(host) { model.section == .restore && self.sameLocation(model.inspected?.packagePath, package.path) && !model.busy }
            XCTAssertFalse(model.confirmingReplacement); XCTAssertFalse(model.confirmingRestore)
            var changed = library.excerpt
            changed.text = "当前文库稍后作出的修改"; try library.db.upsertExcerpt(changed)
            let occupied = library.root.appendingPathComponent("occupied")
            try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)
            let existing = occupied.appendingPathComponent("keep.txt")
            try Data("保留".utf8).write(to: existing)
            model.restorePath = occupied.path
            try await self.press("\r", 36, [], host: host, win: win)
            try await self.wait(host) { model.confirmingRestore }
            try await self.press("\r", 36, [], host: host, win: win)
            try await self.wait(host) { !model.busy && !model.error.isEmpty }
            XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "保留")
            let newRoot = library.root.appendingPathComponent("restored")
            model.restorePath = newRoot.path
            try await self.press("\r", 36, [], host: host, win: win)
            try await self.wait(host) { model.confirmingRestore }
            try await self.press("\r", 36, [], host: host, win: win)
            try await self.wait(host) { !model.busy && model.result?.libraryPath != nil }
            let restored = try MarginDatabase(path: XCTUnwrap(model.result?.libraryPath))
            XCTAssertTrue(self.sameLocation(URL(fileURLWithPath: restored.databasePath).deletingLastPathComponent().path, newRoot.path))
            XCTAssertEqual(restored.getExcerpt(id: changed.id)?.text, library.excerpt.text)
            XCTAssertEqual(library.db.getExcerpt(id: changed.id)?.text, changed.text)
            let bundled = try XCTUnwrap(restored.getDocument(id: library.primary.id))
            XCTAssertTrue(FileManager.default.fileExists(atPath: bundled.filePath))
            XCTAssertEqual(try NotebookVersionStore(database: restored).list(owner: .init(kind: .study,id: library.study.id)).count, 1)
            try await self.press("o", 31, [.command,.shift], host: host, win: win)
            try await self.wait(host) { launches.count == 1 && !model.busy }
            let launch = try XCTUnwrap(launches.first)
            let config = launch.configuration()
            XCTAssertTrue(config.createsNewApplicationInstance)
            XCTAssertEqual(launch.applicationURL, Bundle.main.bundleURL)
            XCTAssertEqual(Set(config.environment.keys), ["AEXUS_MARGIN_DB","AEXUS_MARGIN_SOCK","AEXUS_XMIND_SOCKET"])
            XCTAssertTrue(self.sameLocation(config.environment["AEXUS_MARGIN_DB"], restored.databasePath))
            let current = try MarginLibraryInstanceLaunch(databaseURL: URL(fileURLWithPath: library.db.databasePath))
            let repeated = try MarginLibraryInstanceLaunch(databaseURL: URL(fileURLWithPath: restored.databasePath))
            for key in ["AEXUS_MARGIN_SOCK","AEXUS_XMIND_SOCKET"] {
                let endpoint = try XCTUnwrap(config.environment[key])
                XCTAssertEqual(endpoint, repeated.environment[key]); XCTAssertNotEqual(endpoint, current.environment[key])
                XCTAssertLessThan(endpoint.utf8.count, MemoryLayout.size(ofValue: sockaddr_un().sun_path))
            }
            XCTAssertNotEqual(config.environment["AEXUS_MARGIN_SOCK"], config.environment["AEXUS_XMIND_SOCKET"])
            XCTAssertEqual(library.db.getExcerpt(id: changed.id)?.text, changed.text)
            try await self.capture(host)
            XCTAssertFalse(win.isVisible)
        }
    }

    func testManualAndAutomaticScheduleRunsInAnIsolatedFolderWithAnInjectedLocalInstaller() async throws {
        try await fixture { library in
            let fakeJob = library.root.appendingPathComponent("test-installed-job")
            let model = LibraryBackupWorkspaceModel(store: library.store, configure: { db, folder, frequency, mode in
                try MarginLocalBackupSchedule.configure(database: db, folder: folder, frequency: frequency, mode: mode, install: { _, enabled in
                    if enabled { try Data("scheduled".utf8).write(to: fakeJob, options: .atomic) }
                    else if FileManager.default.fileExists(atPath: fakeJob.path) { try FileManager.default.removeItem(at: fakeJob) }
                })
            })
            let host = NSHostingView(rootView: LibraryBackupWorkspace(store: library.store, model: model, close: {}))
            let win = self.window(host)
            defer { win.contentView = nil; win.close() }
            model.section = .schedule
            try await self.wait(host) { model.savedSchedule != nil }
            XCTAssertEqual(model.savedSchedule?.frequency, .manual)
            XCTAssertNil(model.savedSchedule?.folder)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fakeJob.path))
            let folder = library.root.appendingPathComponent("scheduled")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            model.scheduleFolder = folder.path; model.frequency = .daily; model.includesOriginals = false
            try await self.press("s", 1, .command, host: host, win: win)
            try await self.wait(host) { !model.busy && model.savedSchedule?.frequency == .daily }
            XCTAssertTrue(FileManager.default.fileExists(atPath: fakeJob.path))
            XCTAssertEqual(model.savedSchedule?.mode, .notesAndHistory)
            try await self.press("\r", 36, .command, host: host, win: win)
            try await self.wait(host) { !model.busy && model.result?.mode == .notesAndHistory }
            let receipt = try XCTUnwrap(model.result)
            XCTAssertEqual(receipt.sourceDocumentCount, 0); XCTAssertEqual(receipt.counts["versions"], 1)
            XCTAssertNotNil(model.savedSchedule?.lastSuccess)
            XCTAssertNotNil(model.savedSchedule?.lastAttempt)
            XCTAssertTrue(self.sameLocation(model.savedSchedule?.lastPackage, receipt.packagePath))
            let clone = try MarginLibraryArchive.restoreNew(from: URL(fileURLWithPath: receipt.packagePath),
                to: library.root.appendingPathComponent("scheduled-copy"))
            let fresh = try MarginDatabase(path: XCTUnwrap(clone.libraryPath))
            XCTAssertEqual(try MarginLocalBackupSchedule.status(for: fresh).frequency, .manual)
            XCTAssertNil(try MarginLocalBackupSchedule.status(for: fresh).folder)
            model.frequency = .manual; model.includesOriginals = true
            try await self.press("s", 1, .command, host: host, win: win)
            try await self.wait(host) { !model.busy && model.savedSchedule?.frequency == .manual }
            XCTAssertFalse(FileManager.default.fileExists(atPath: fakeJob.path))
            XCTAssertEqual(model.savedSchedule?.mode, .full)
            let broken = folder.appendingPathComponent("Aexus-damaged.aexusbackup")
            try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
            try Data("broken".utf8).write(to: broken.appendingPathComponent("manifest.json"))
            await model.readSchedule()
            XCTAssertTrue(model.history.contains { $0.report == nil && $0.error != nil })
            XCTAssertTrue(model.history.contains { self.sameLocation($0.packagePath, receipt.packagePath) && $0.report != nil })
            try await self.press("i", 34, .command, host: host, win: win)
            try await self.wait(host) { model.section == .restore && !model.busy && model.inspected?.packageDigest == receipt.packageDigest }
            XCTAssertFalse(win.isVisible)
        }
    }

    func testReplacingCurrentRequiresDistinctConfirmationAndRejectsAnArchiveChangedAfterInspection() async throws {
        try await fixture { library in
            let package = library.root.appendingPathComponent("chosen.aexusbackup")
            _ = try MarginLibraryArchive.export(database: library.db, mode: .full, to: package)
            var changed = library.excerpt; changed.text = "Later edit"; try library.db.upsertExcerpt(changed)
            let newer = library.root.appendingPathComponent("new.aexusbackup")
            _ = try MarginLibraryArchive.export(database: library.db, mode: .full, to: newer)
            let original = library.root.appendingPathComponent("original.aexusbackup")
            var launches: [MarginLibraryInstanceLaunch] = []
            let model = LibraryBackupWorkspaceModel(store: library.store, launchLibrary: { launches.append($0) })
            library.store.theme = .darkBlack
            let host = NSHostingView(rootView: LibraryBackupWorkspace(store: library.store, model: model, close: {}).preferredColorScheme(.dark))
            let win = self.window(host, width: 620, height: 690)
            win.appearance = NSAppearance(named: .darkAqua)
            defer { win.contentView = nil; win.close() }
            library.store.inspectLibraryBackup(at: package)
            try await self.wait(host) { model.inspected != nil && !model.busy }
            try await self.press("r", 15, [.command,.option], host: host, win: win)
            try await self.wait(host) { model.confirmingReplacement }
            XCTAssertFalse(model.confirmingRestore)
            try FileManager.default.moveItem(at: package, to: original)
            try FileManager.default.moveItem(at: newer, to: package)
            try await self.press("r", 15, [.command,.option,.shift], host: host, win: win)
            try await self.wait(host) { !model.busy && !model.error.isEmpty }
            XCTAssertEqual(library.db.getExcerpt(id: changed.id)?.text, "Later edit")
            XCTAssertNil(model.previousDatabasePath)
            library.store.inspectLibraryBackup(at: original)
            try await self.wait(host) { !model.busy && self.sameLocation(model.inspected?.packagePath, original.path) }
            try await self.press("r", 15, [.command,.option], host: host, win: win)
            try await self.wait(host) { model.confirmingReplacement }
            try await self.press("\u{1b}", 53, [], host: host, win: win)
            XCTAssertFalse(model.confirmingReplacement)
            XCTAssertEqual(library.db.getExcerpt(id: changed.id)?.text, "Later edit")
            try await self.press("r", 15, [.command,.option], host: host, win: win)
            try await self.wait(host) { model.confirmingReplacement }
            try await self.press("r", 15, [.command,.option,.shift], host: host, win: win)
            try await self.wait(host) { !model.busy && (model.previousDatabasePath != nil || !model.error.isEmpty) }
            XCTAssertEqual(model.error, "")
            XCTAssertEqual(model.replacedDatabasePath, library.db.databasePath)
            XCTAssertEqual(library.db.getExcerpt(id: changed.id)?.text, library.excerpt.text)
            let prior = try MarginDatabase(path: XCTUnwrap(model.previousDatabasePath))
            XCTAssertEqual(prior.getExcerpt(id: changed.id)?.text, "Later edit")
            try await self.press("o", 31, [.command,.shift], host: host, win: win)
            try await self.wait(host) { launches.count == 1 && !model.busy }
            XCTAssertTrue(self.sameLocation(launches[0].environment["AEXUS_MARGIN_DB"], prior.databasePath))
            XCTAssertTrue(launches[0].configuration().createsNewApplicationInstance)
            XCTAssertLessThanOrEqual(host.bounds.width, 621)
            try await self.capture(host, suffix: "-narrow-dark")
            XCTAssertFalse(win.isVisible)
        }
    }

    func testExplicitMergeKeepsTheLiveOwnersAndSelectsImportedCopiesInTheRealShelf() async throws {
        try await fixture { library in
            let package = library.root.appendingPathComponent("merge-source.aexusbackup")
            _ = try MarginLibraryArchive.export(database: library.db, mode: .full, to: package)
            var changed = library.excerpt; changed.text = "Current owner's newer note"; try library.db.upsertExcerpt(changed)
            let model = LibraryBackupWorkspaceModel(store: library.store)
            let host = NSHostingView(rootView: MainLibraryShellView(store: library.store, backupSession: model))
            let win = self.window(host)
            defer { win.contentView = nil; win.close() }
            library.store.inspectLibraryBackup(at: package)
            try await self.wait(host) { model.inspected != nil && !model.busy }
            try await self.press("m", 46, [.command,.option], host: host, win: win)
            try await self.wait(host) { model.confirmation == .merge }
            XCTAssertFalse(model.confirmingReplacement)
            XCTAssertEqual(library.db.listDocuments().count, 2)
            try await self.press("m", 46, [.command,.option,.shift], host: host, win: win)
            try await self.wait(host) { !model.busy && (model.imported != nil || !model.error.isEmpty) }
            XCTAssertEqual(model.error, "")
            let copied = try XCTUnwrap(model.imported)
            XCTAssertEqual(copied.documents.count, 2); XCTAssertEqual(copied.studies.count, 1); XCTAssertEqual(copied.versions, 1)
            let copiedStudy = try XCTUnwrap(copied.studyIDs[library.study.id])
            XCTAssertNotEqual(copiedStudy, library.study.id)
            XCTAssertEqual(library.db.listExcerpts(studySetID: copiedStudy).first?.text, library.excerpt.text)
            XCTAssertEqual(library.db.getExcerpt(id: changed.id)?.text, changed.text)
            XCTAssertEqual(try NotebookVersionStore(database: library.db).list(owner: .init(kind: .study,id: library.study.id)).count, 1)
            XCTAssertEqual(try NotebookVersionStore(database: library.db).list(owner: .init(kind: .study,id: copiedStudy)).count, 1)
            try await self.press("o", 31, [.command,.shift], host: host, win: win)
            XCTAssertNil(library.store.libraryUtilitySection)
            XCTAssertEqual(library.store.workspaceMode, .studySets)
            XCTAssertEqual(library.store.selectedStudySetIDs, copied.studies)
            XCTAssertEqual(library.store.selectedDocumentIDs, copied.documents)
            XCTAssertFalse(win.isVisible)
        }
    }
}
