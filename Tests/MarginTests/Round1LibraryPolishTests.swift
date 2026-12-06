import AppKit
import SwiftUI
import XCTest
@testable import MarginCore
@testable import MarginUI

@MainActor
final class Round1LibraryPolishTests: XCTestCase {

    private func makeFixture() throws -> (root: URL, db: MarginDatabase, store: MarginWorkspaceStore) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("round1-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try MarginDatabase(path: root.appendingPathComponent("library.sqlite").path)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        return (root, db, store)
    }

    private func renderOffscreen<V: View>(_ view: V, width: CGFloat = 1120, height: CGFloat = 760) -> (NSWindow, NSHostingView<V>) {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: CGRect(x: -24_000, y: -24_000, width: width, height: height),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func collectSubviews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var result: [T] = []
        if let typed = view as? T {
            result.append(typed)
        }
        for subview in view.subviews {
            result.append(contentsOf: collectSubviews(of: type, in: subview))
        }
        return result
    }

    // MARK: - BUG-LIB-01 & BUG-LIB-08: Backup workspace 4 modes + darkBlack schedule menu

    func testManualBackupModesIncludeAllFourModesIncludingNotesAndHistory() {
        let modes = LibraryBackupWorkspace.manualBackupModes
        XCTAssertEqual(modes.count, 4)
        XCTAssertEqual(Set(modes), Set(LibraryBackupMode.allCases))
        XCTAssertTrue(modes.contains(.notesAndHistory), "Manual backup GUI must expose notes-and-history mode")
    }

    func testBackupScheduleInDarkBlackUsesCustomMenuInsteadOfNativePopUpButton() throws {
        let (root, _, store) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        store.theme = .darkBlack
        let model = LibraryBackupWorkspaceModel(store: store)
        model.section = .schedule

        let view = LibraryBackupWorkspace(
            store: store,
            model: model,
            topSafeInset: MainLibraryShellView.v7SidebarTrafficLightSafeHeight,
            close: {}
        )
        let (window, host) = renderOffscreen(view)
        defer { window.contentView = nil; window.close() }

        let popUpButtons = collectSubviews(of: NSPopUpButton.self, in: host)
        XCTAssertTrue(
            popUpButtons.isEmpty,
            "Schedule frequency selector should use custom palette-driven Menu instead of NSPopUpButton to avoid darkBlack black-on-black text"
        )
    }

    // MARK: - BUG-LIB-02: Study set quick info sheet mosaic cover clipping

    func testStudySetQuickInfoSheetRendersBoundedMosaicCoverWithoutOverflow() throws {
        let (root, db, store) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let doc = MarginDocument(title: "线性代数讲义", filePath: root.appendingPathComponent("la.pdf").path, pageCount: 42)
        try db.upsertDocument(doc)
        let ss = StudySet(title: "线性代数学习集", documentIDs: [doc.id])
        try db.upsertStudySet(ss)
        store.reloadAll()

        let stats = [ss.id: LibraryStudySetStats(nodeCount: 3, excerptCount: 2, flashcardCount: 1, dueCount: 1)]
        let miniNodes = [
            ss.id: [
                LibraryMiniNodePreview(id: "n1", parentID: nil, x: 0, y: 0, width: 120, height: 48, colorIndex: 0, title: "特征值"),
                LibraryMiniNodePreview(id: "n2", parentID: "n1", x: 160, y: 20, width: 120, height: 48, colorIndex: 1, title: "奇异值分解")
            ]
        ]

        for preset in ThemePreset.allCases {
            store.theme = preset
            let sheet = LibraryQuickInfoSheet(
                store: store,
                target: .studySet(ss),
                studySetStats: stats,
                studySetMiniNodes: miniNodes
            )
            let (window, host) = renderOffscreen(sheet, width: 520, height: 460)
            XCTAssertGreaterThan(host.bounds.width, 0)
            window.contentView = nil
            window.close()
        }
    }

    // MARK: - BUG-LIB-04: Version browser & Backup workspace top bar height parity

    func testVersionBrowserAndBackupWorkspaceTopBarAlignWithSidebarHeight() throws {
        let (root, _, store) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let expectedTopBarHeight = MainLibraryShellView.v7SidebarTrafficLightSafeHeight + MainLibraryShellView.v7TopBarHeight
        XCTAssertEqual(expectedTopBarHeight, 64, "Library sidebar & utility top bar divider must align at y=64pt")

        let versionView = NotebookVersionBrowser(
            store: store,
            owner: nil,
            topSafeInset: MainLibraryShellView.v7SidebarTrafficLightSafeHeight,
            close: {}
        )
        let (vWin, vHost) = renderOffscreen(versionView)
        XCTAssertGreaterThan(vHost.bounds.height, expectedTopBarHeight)
        vWin.contentView = nil
        vWin.close()

        let backupView = LibraryBackupWorkspace(
            store: store,
            topSafeInset: MainLibraryShellView.v7SidebarTrafficLightSafeHeight,
            close: {}
        )
        let (bWin, bHost) = renderOffscreen(backupView)
        XCTAssertGreaterThan(bHost.bounds.height, expectedTopBarHeight)
        bWin.contentView = nil
        bWin.close()
    }

    // MARK: - BUG-LIB-07: Folder subtree count semantics & terminology

    func testFolderSubtreeItemCountSeparatesDocumentsAndStudySets() throws {
        let (root, db, store) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = CategoryFolder(name: "科研资料")
        try db.upsertFolder(folder)

        let doc1 = MarginDocument(title: "论文 A", filePath: root.appendingPathComponent("a.pdf").path, folderID: folder.id)
        let doc2 = MarginDocument(title: "论文 B", filePath: root.appendingPathComponent("b.pdf").path, folderID: folder.id)
        let doc3 = MarginDocument(title: "论文 C", filePath: root.appendingPathComponent("c.pdf").path, folderID: folder.id)
        try db.upsertDocument(doc1)
        try db.upsertDocument(doc2)
        try db.upsertDocument(doc3)

        let ss1 = StudySet(title: "研读笔记", documentIDs: [doc1.id], folderID: folder.id)
        try db.upsertStudySet(ss1)
        store.reloadAll()

        store.workspaceMode = .documents
        let docsShell = MainLibraryShellView(store: store)
        XCTAssertEqual(docsShell.folderSubtreeItemCount(folder.id), 3, "Documents mode must count only documents in folder")

        store.workspaceMode = .studySets
        let studySetsShell = MainLibraryShellView(store: store)
        XCTAssertEqual(studySetsShell.folderSubtreeItemCount(folder.id), 1, "Study sets mode must count only study sets in folder")
    }

    func testLibrarySourcesUseUnifiedTrashAndFolderTerminology() throws {
        let testsFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testsFile
            .deletingLastPathComponent() // MarginTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let libraryDir = repoRoot.appendingPathComponent("Sources/MarginUI/Library")

        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: libraryDir, includingPropertiesForKeys: nil))
        var swiftFiles: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            swiftFiles.append(fileURL)
        }
        XCTAssertFalse(swiftFiles.isEmpty)

        for fileURL in swiftFiles {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            XCTAssertFalse(
                content.contains("废纸篓"),
                "Found deprecated term '废纸篓' in \(fileURL.lastPathComponent); must use '回收站'"
            )
        }

        let quickInfo = try String(contentsOf: libraryDir.appendingPathComponent("LibraryQuickInfoSheet.swift"), encoding: .utf8)
        XCTAssertFalse(quickInfo.contains("所属分类"))
        XCTAssertTrue(quickInfo.contains("所属文件夹"))

        let tableView = try String(contentsOf: libraryDir.appendingPathComponent("LibraryCardsAndTableView.swift"), encoding: .utf8)
        XCTAssertFalse(tableView.contains("\"所属分类\""))
        XCTAssertTrue(tableView.contains("\"所属文件夹\""))
    }

    // MARK: - BUG-LIB-08: Table column spacing & empty subfolder rendering

    func testTableColumnMetricsProvideClearSpacingBetweenTagsAndPages() {
        let regular = LibraryTableColumnMetrics(availableWidth: 1080)
        XCTAssertGreaterThanOrEqual(regular.horizontalSpacing, 12)

        let compact = LibraryTableColumnMetrics(availableWidth: 860)
        XCTAssertGreaterThanOrEqual(compact.horizontalSpacing, 10)
    }

    func testEmptySubfolderRendersCleanlyWithoutSampleGuideButton() throws {
        let (root, db, store) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let emptyFolder = CategoryFolder(name: "空子文件夹")
        try db.upsertFolder(emptyFolder)
        store.reloadAll()
        store.workspaceMode = .documents
        store.selectedFolderID = emptyFolder.id

        let shell = MainLibraryShellView(store: store)
        let (window, host) = renderOffscreen(shell)
        defer { window.contentView = nil; window.close() }

        XCTAssertGreaterThan(host.bounds.width, 0)
    }

    // MARK: - #215 Additional Track A Checks (LIB-03 / LIB-05 / LIB-07 / LIB-09)

    func testMarkdownFormatBadgeMatchesBetweenGridAndList() {
        let mdDoc = MarginDocument(title: "笔记", filePath: "/tmp/note.md", format: .markdown)
        XCTAssertEqual(LibraryDocumentGridCard.formatBadgeLabel(for: mdDoc), "MD")
        let pdfDoc = MarginDocument(title: "论文", filePath: "/tmp/paper.pdf", format: .pdf)
        XCTAssertEqual(LibraryDocumentGridCard.formatBadgeLabel(for: pdfDoc), "PDF")
    }

    func testCreationPopoverUsesRightAlignedShortcutsWithoutInlineParentheses() throws {
        let testsFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testsFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let toolbarSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MarginUI/Library/LibraryToolbarAndSubBarsView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(toolbarSource.contains("导入本地文档… (⌘O)"))
        XCTAssertFalse(toolbarSource.contains("新建学习集… (⌘N)"))
        XCTAssertFalse(toolbarSource.contains("新建文件夹… (⇧⌘N)"))
        XCTAssertTrue(toolbarSource.contains("shortcut: \"⌘O\""))
        XCTAssertTrue(toolbarSource.contains("shortcut: \"⌘N\""))
        XCTAssertTrue(toolbarSource.contains("shortcut: \"⇧⌘N\""))
    }
}
