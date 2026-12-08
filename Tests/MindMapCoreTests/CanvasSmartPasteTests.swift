import AppKit
import XCTest
@testable import MindMapCore
@testable import MindMapCodec
@testable import MindMapCanvas

@MainActor
final class CanvasSmartPasteTests: XCTestCase {

    private func makeStore() -> MindStore {
        var child = Topic(title: "Engineering", children: [
            Topic(title: "Canvas"),
            Topic(title: "Codec")
        ])
        child.labels = ["core"]
        let root = Topic(title: "Product Roadmap", children: [
            child,
            Topic(title: "Design")
        ])
        return MindStore(workbook: Workbook(sheets: [Sheet(title: "Main", root: root)]))
    }

    private func withUniquePasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try TopicClipboard.withPasteboard(pasteboard) {
            try body(pasteboard)
        }
    }

    // MARK: - Smart Markdown & Mermaid Paste

    func testSmartPasteMarkdownOutlineUnderSelectedTopicInSingleUndoTransaction() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = makeStore()
        let target = try XCTUnwrap(store.sheet.root.children.first)
        store.selection = [target.id]
        let before = store.workbook

        let markdown = """
        # Launch Checklist
        ## Backend
        - [x] API Gateway [P1] (infra)
          > Verify rate limits before release.
        - [ ] Database Migration
        ## Frontend
        - Dark Mode Polish
        """

        withUniquePasteboard { pb in
            pb.clearContents()
            XCTAssertTrue(pb.setString(markdown, forType: .string))
            TopicClipboard.paste(into: store)
        }

        let updatedTarget = try XCTUnwrap(store.sheet.find(target.id))
        XCTAssertEqual(updatedTarget.children.count, 3)
        let pastedRoot = try XCTUnwrap(updatedTarget.children.last)
        XCTAssertEqual(pastedRoot.title, "Launch Checklist")
        XCTAssertEqual(pastedRoot.children.map(\.title), ["Backend", "Frontend"])
        let backendChildren = pastedRoot.children[0].children
        XCTAssertEqual(backendChildren.count, 2)
        XCTAssertEqual(backendChildren[0].title, "API Gateway")
        XCTAssertEqual(backendChildren[0].task?.progress, 100)
        XCTAssertEqual(backendChildren[0].labels, ["infra"])
        XCTAssertEqual(backendChildren[0].notes, "Verify rate limits before release.")
        XCTAssertEqual(store.selection, [pastedRoot.id])
        XCTAssertNil(store.editingID)

        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.workbook, before)
        XCTAssertFalse(store.canUndo)
    }

    func testSmartPasteMarkdownSiblingBulletsDefaultsToRootWhenNoSelection() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = makeStore()
        store.selection = []
        let initialRootChildCount = store.sheet.root.children.count

        let bullets = """
        - Alpha
          - Alpha Child
        - Beta
        """

        withUniquePasteboard { pb in
            pb.clearContents()
            XCTAssertTrue(pb.setString(bullets, forType: .string))
            TopicClipboard.paste(into: store)
        }

        let added = Array(store.sheet.root.children.dropFirst(initialRootChildCount))
        XCTAssertEqual(added.map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(added[0].children.map(\.title), ["Alpha Child"])
        XCTAssertEqual(store.selection, Set(added.map(\.id)))
    }

    func testSmartPasteMermaidMindmapBlock() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = makeStore()
        let design = try XCTUnwrap(store.sheet.root.children.last)
        store.selection = [design.id]
        let before = store.workbook

        let mermaid = """
        ```mermaid
        mindmap
          root((Design System))
            Typography
              Headings
              Body
            Color Tokens
        ```
        """

        withUniquePasteboard { pb in
            pb.clearContents()
            XCTAssertTrue(pb.setString(mermaid, forType: .string))
            TopicClipboard.paste(into: store)
        }

        let updatedDesign = try XCTUnwrap(store.sheet.find(design.id))
        XCTAssertEqual(updatedDesign.children.count, 1)
        let pastedRoot = try XCTUnwrap(updatedDesign.children.first)
        XCTAssertEqual(pastedRoot.title, "Design System")
        XCTAssertEqual(pastedRoot.children.map(\.title), ["Typography", "Color Tokens"])
        XCTAssertEqual(pastedRoot.children[0].children.map(\.title), ["Headings", "Body"])
        XCTAssertEqual(store.selection, [pastedRoot.id])

        store.undo()
        XCTAssertEqual(store.workbook, before)
    }

    func testPlainTextPasteFallbackPreserved() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = makeStore()
        store.selection = [store.sheet.root.id]
        let initialCount = store.sheet.root.children.count

        withUniquePasteboard { pb in
            pb.clearContents()
            XCTAssertTrue(pb.setString("Just a regular note line", forType: .string))
            TopicClipboard.paste(into: store)
        }

        XCTAssertEqual(store.sheet.root.children.count, initialCount + 1)
        let pasted = try XCTUnwrap(store.sheet.root.children.last)
        XCTAssertEqual(pasted.title, "Just a regular note line")
        XCTAssertTrue(pasted.children.isEmpty)
        XCTAssertEqual(store.selection, [pasted.id])
    }

    func testNativeXmindClipboardTakesPriorityOverMarkdownString() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let source = makeStore()
        let branch = try XCTUnwrap(source.sheet.root.children.first)
        source.selection = [branch.id]

        let destination = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Dest"))]))
        destination.selection = [destination.sheet.root.id]

        withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copy(from: source))
            // Confirm native pasteboard also carries plain string, and native payload still wins
            XCTAssertNotNil(pb.string(forType: .string))
            TopicClipboard.paste(into: destination)
        }

        let pasted = try XCTUnwrap(destination.sheet.root.children.first)
        XCTAssertEqual(pasted.title, "Engineering")
        XCTAssertEqual(pasted.labels, ["core"])
        XCTAssertEqual(pasted.children.map(\.title), ["Canvas", "Codec"])
        XCTAssertNotEqual(pasted.id, branch.id)
    }

    // MARK: - Copy Branch As & Copy Map As

    func testCopyBranchAsAllFormats() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = makeStore()
        let branch = try XCTUnwrap(store.sheet.root.children.first)

        // Markdown + round-trip paste
        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyBranch(branch.id, from: store, as: .markdown))
            let md = try XCTUnwrap(pb.string(forType: .string))
            XCTAssertTrue(md.contains("# Engineering"))
            XCTAssertTrue(md.contains("Canvas"))
            XCTAssertTrue(md.contains("Codec"))

            let dest = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Target"))]))
            dest.selection = [dest.sheet.root.id]
            TopicClipboard.paste(into: dest)
            let pasted = try XCTUnwrap(dest.sheet.root.children.first)
            XCTAssertEqual(pasted.title, "Engineering")
            XCTAssertEqual(pasted.children.map(\.title), ["Canvas", "Codec"])
        }

        // Mermaid + round-trip paste
        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyBranch(branch.id, from: store, as: .mermaid))
            let mmd = try XCTUnwrap(pb.string(forType: .string))
            XCTAssertTrue(mmd.contains("mindmap"))
            XCTAssertTrue(mmd.contains("Engineering"))
            XCTAssertTrue(mmd.contains("Canvas"))

            let dest = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Target"))]))
            dest.selection = [dest.sheet.root.id]
            TopicClipboard.paste(into: dest)
            let pasted = try XCTUnwrap(dest.sheet.root.children.first)
            XCTAssertEqual(pasted.title, "Engineering")
            XCTAssertEqual(pasted.children.map(\.title), ["Canvas", "Codec"])
        }

        // PNG (2x) — both .png and .tiff
        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyBranch(branch.id, from: store, as: .png))
            let png = try XCTUnwrap(pb.data(forType: .png))
            let tiff = try XCTUnwrap(pb.data(forType: .tiff))
            XCTAssertGreaterThan(png.count, 100)
            XCTAssertGreaterThan(tiff.count, 100)
            // PNG magic header: 89 50 4E 47
            XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        }

        // SVG
        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyBranch(branch.id, from: store, as: .svg))
            let svg = try XCTUnwrap(pb.string(forType: .string))
            XCTAssertTrue(svg.contains("<svg"))
            XCTAssertTrue(svg.contains("Engineering"))
            XCTAssertNotNil(pb.data(forType: NSPasteboard.PasteboardType("public.svg-image")))
        }
    }

    func testCopyMapAsAllFormats() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = makeStore()

        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyMap(from: store, as: .markdown))
            let md = try XCTUnwrap(pb.string(forType: .string))
            XCTAssertTrue(md.contains("# Product Roadmap"))
            XCTAssertTrue(md.contains("Engineering"))
            XCTAssertTrue(md.contains("Design"))
        }

        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyMap(from: store, as: .mermaid))
            let mmd = try XCTUnwrap(pb.string(forType: .string))
            XCTAssertTrue(mmd.contains("mindmap"))
            XCTAssertTrue(mmd.contains("Product Roadmap"))
        }

        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyMap(from: store, as: .png))
            let png = try XCTUnwrap(pb.data(forType: .png))
            let tiff = try XCTUnwrap(pb.data(forType: .tiff))
            XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
            XCTAssertGreaterThan(tiff.count, 100)
        }

        try withUniquePasteboard { pb in
            XCTAssertTrue(TopicClipboard.copyMap(from: store, as: .svg))
            let svg = try XCTUnwrap(pb.string(forType: .string))
            XCTAssertTrue(svg.contains("<svg"))
            XCTAssertTrue(svg.contains("Product Roadmap"))
        }
    }

    func testContextMenuCopyAsSubmenusAndToastNotifications() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = makeStore()
        let canvas = MapCanvas(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        canvas.store = store
        canvas.refresh()

        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 1200, height: 800),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = canvas

        // 1. Single-topic context menu on root
        let rootNode = try XCTUnwrap(canvas.nodes[store.sheet.root.id])
        let rootScreen = canvas.camera.screen(CGPoint(x: rootNode.frame.midX, y: rootNode.frame.midY))
        let topicEvent = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseUp,
            location: canvas.convert(rootScreen, to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0
        ))
        let topicMenu = try XCTUnwrap(canvas.makeContextMenu(for: topicEvent))
        let copyAsItem = try XCTUnwrap(topicMenu.item(withTitle: "Copy As"))
        let copyAsSubmenu = try XCTUnwrap(copyAsItem.submenu)
        XCTAssertNotNil(copyAsSubmenu.item(withTitle: "Copy Branch as Markdown"))
        XCTAssertNotNil(copyAsSubmenu.item(withTitle: "Copy Branch as Mermaid"))
        XCTAssertNotNil(copyAsSubmenu.item(withTitle: "Copy Branch as PNG Image (2×)"))
        XCTAssertNotNil(copyAsSubmenu.item(withTitle: "Copy Branch as SVG"))

        final class ToastBox: @unchecked Sendable {
            var messages: [String] = []
        }
        let toastBox = ToastBox()
        let observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("AexusShowToast"),
            object: store,
            queue: nil
        ) { note in
            if let message = note.userInfo?["message"] as? String {
                toastBox.messages.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        try withUniquePasteboard { pb in
            let pngItem = try XCTUnwrap(copyAsSubmenu.item(withTitle: "Copy Branch as PNG Image (2×)"))
            if let action = pngItem.action {
                _ = canvas.perform(action, with: pngItem)
            }
            XCTAssertNotNil(pb.data(forType: .png))
            XCTAssertNotNil(pb.data(forType: .tiff))
        }
        XCTAssertEqual(toastBox.messages.last, "Copied Branch as PNG (2×)")

        // 2. Empty-canvas context menu
        let emptyEvent = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseUp,
            location: CGPoint(x: 10, y: 10),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        ))
        let emptyMenu = try XCTUnwrap(canvas.makeContextMenu(for: emptyEvent))
        let copyMapItem = try XCTUnwrap(emptyMenu.item(withTitle: "Copy Map As"))
        let copyMapSubmenu = try XCTUnwrap(copyMapItem.submenu)
        XCTAssertNotNil(copyMapSubmenu.item(withTitle: "Copy as Markdown"))
        XCTAssertNotNil(copyMapSubmenu.item(withTitle: "Copy as Mermaid"))
        XCTAssertNotNil(copyMapSubmenu.item(withTitle: "Copy as PNG Image (2×)"))
        XCTAssertNotNil(copyMapSubmenu.item(withTitle: "Copy as SVG"))

        try withUniquePasteboard { pb in
            let mdItem = try XCTUnwrap(copyMapSubmenu.item(withTitle: "Copy as Markdown"))
            if let action = mdItem.action {
                _ = canvas.perform(action, with: mdItem)
            }
            XCTAssertTrue(pb.string(forType: .string)?.contains("# Product Roadmap") == true)
        }
        XCTAssertEqual(toastBox.messages.last, "Copied Map as Markdown")
    }
}
