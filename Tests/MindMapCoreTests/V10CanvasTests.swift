import XCTest
import AppKit
import ImageIO
import Combine
import MindMapCore
@testable import MindMapCanvas

/// Behavior contracts for the native renderer changes. Manager alone executes
/// these cases; all AppKit hosts remain invisible with prohibited activation.
final class V10CanvasTests: XCTestCase {
    func testSparseReflowKeepsFixedGeometryAndTargetMetadata() throws {
        let ids = (0..<5_001).map { _ in UUID() }
        let owner = ids[0], moving = ids[3], stable = ids[4], empty = UUID()
        var destination: [UUID: CGRect] = [:]
        for (index, id) in ids.enumerated() {
            destination[id] = CGRect(x: CGFloat((index % 64) * 80), y: CGFloat((index / 64) * 50),
                                     width: 60, height: 30)
        }
        let end = try XCTUnwrap(destination[moving])
        var source = destination
        source[moving] = end.offsetBy(dx: -40, dy: 20)
        let finalCell = end.insetBy(dx: -8, dy: -6)
        let stationaryCell = try XCTUnwrap(destination[stable]).insetBy(dx: -8, dy: -6)
        let target = LayoutResult(frames: destination,
            edges: [LayoutEdge(parent: owner, child: moving)],
            cellGroups: [owner: [moving: finalCell, stable: stationaryCell], empty: [:]],
            resolvedSkeletons: [owner: .matrix], reversedSiblingOrder: [moving])
        let start = LayoutResult(frames: source, edges: [],
            cellGroups: [owner: [moving: finalCell.offsetBy(dx: -40, dy: 20), stable: stationaryCell]])
        let tween = CanvasLayoutTween(from: start, to: target)
        // Sampling out of order must never mutate retained source/target buffers.
        for progress in [CGFloat(0.5), 0.25, 0.75, 0, 1, 0.5] {
            let value = tween.value(at: progress)
            XCTAssertEqual(value.frames.count, ids.count)
            XCTAssertEqual(value.frames[moving], end.offsetBy(dx: -40 * (1 - progress), dy: 20 * (1 - progress)))
            XCTAssertEqual(value.cellGroups[owner]?[moving], finalCell.offsetBy(dx: -40 * (1 - progress), dy: 20 * (1 - progress)))
            for id in ids where id != moving { XCTAssertEqual(value.frames[id], destination[id]) }
            XCTAssertEqual(value.cellGroups[owner]?[stable], stationaryCell)
            XCTAssertEqual(try XCTUnwrap(value.cellGroups[empty]).count, 0)
            XCTAssertEqual(value.edges, target.edges)
            XCTAssertEqual(value.resolvedSkeletons, target.resolvedSkeletons)
            XCTAssertEqual(value.reversedSiblingOrder, target.reversedSiblingOrder)
        }
        XCTAssertEqual(target.frames[moving], end)
        XCTAssertEqual(start.frames[moving], end.offsetBy(dx: -40, dy: 20))
    }

    func testGeometryFreeTransitionRetainsExactDestination() throws {
        let owner = UUID(), child = UUID(), empty = UUID()
        let fixed = CGRect(x: -CGFloat.zero, y: 12, width: 40, height: 20)
        let target = LayoutResult(frames: [owner: fixed, child: fixed.offsetBy(dx: 80, dy: 30)],
            edges: [LayoutEdge(parent: owner, child: child)],
            cellGroups: [owner: [child: fixed.insetBy(dx: -4, dy: -2)], empty: [:]],
            resolvedSkeletons: [owner: .treeTable], reversedSiblingOrder: [child])
        let tween = CanvasLayoutTween(from: target, to: target)
        for progress in [CGFloat(-1), 0, 0.1, 0.7, 1, .nan, .infinity] {
            let value = tween.value(at: progress)
            XCTAssertEqual(value.frames, target.frames)
            XCTAssertEqual(try XCTUnwrap(value.frames[owner]).origin.x.sign, .minus)
            XCTAssertEqual(value.cellGroups, target.cellGroups)
            XCTAssertEqual(value.cells, target.cells)
            XCTAssertEqual(value.edges, target.edges)
            XCTAssertEqual(value.resolvedSkeletons, target.resolvedSkeletons)
            XCTAssertEqual(value.reversedSiblingOrder, target.reversedSiblingOrder)
        }
    }

    @MainActor func testRootOnlyCanvasCutPreservesClipboardAndHistory() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let root = Topic(title: "Central", children: [Topic(title: "Keep")])
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: root)]))
        store.selection = [root.id]
        let original = store.workbook, revision = store.revision
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Previous clipboard", forType: .string)
        let changeCount = pasteboard.changeCount
        let canvas = MapCanvas(frame: .zero)
        canvas.store = store
        defer { canvas.store = nil }
        var publications = 0
        let observation = store.$selection.dropFirst().sink { _ in publications += 1 }
        TopicClipboard.withPasteboard(pasteboard) { canvas.cut(nil) }
        withExtendedLifetime(observation) {}
        XCTAssertEqual(store.workbook, original)
        XCTAssertEqual(store.revision, revision)
        XCTAssertFalse(store.canUndo)
        XCTAssertEqual(store.selection, [root.id])
        XCTAssertEqual(publications, 0)
        XCTAssertEqual(pasteboard.changeCount, changeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "Previous clipboard")
    }

    @MainActor func testMixedRootCanvasCutTransfersOnlyRemovableForestWithUndo() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let leaf = Topic(title: "Leaf")
        let branch = Topic(title: "Move", children: [leaf])
        let untouched = Topic(title: "Keep")
        let root = Topic(title: "Central", children: [branch, untouched])
        var sheet = Sheet(root: root)
        sheet.relationships = [Relationship(source: branch.id, target: leaf.id)]
        let store = MindStore(workbook: Workbook(sheets: [sheet]))
        let originalSelection: Set<UUID> = [root.id, branch.id]
        store.selection = originalSelection
        let original = store.workbook
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let canvas = MapCanvas(frame: .zero)
        canvas.store = store
        defer { canvas.store = nil }
        var selections: [Set<UUID>] = []
        let observation = store.$selection.dropFirst().sink { selections.append($0) }
        let destination = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Destination"))]))
        destination.selection = [destination.sheet.root.id]
        TopicClipboard.withPasteboard(pasteboard) {
            canvas.cut(nil)
            TopicClipboard.paste(into: destination)
        }
        withExtendedLifetime(observation) {}
        XCTAssertEqual(store.sheet.root.children.map(\.title), ["Keep"])
        XCTAssertEqual(destination.sheet.root.children.map(\.title), ["Move"])
        let copied = try XCTUnwrap(destination.sheet.root.children.first)
        let copiedLeaf = try XCTUnwrap(copied.children.first)
        XCTAssertEqual(copiedLeaf.title, "Leaf")
        XCTAssertNotEqual(copied.id, branch.id)
        XCTAssertEqual(destination.sheet.relationships.count, 1)
        XCTAssertEqual(destination.sheet.relationships.first?.source, copied.id)
        XCTAssertEqual(destination.sheet.relationships.first?.target, copiedLeaf.id)
        XCTAssertFalse(selections.contains([branch.id]), "Copy preparation must not publish a temporary root-free selection")
        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertEqual(store.selection, originalSelection)
    }

    @MainActor func testCrossWorkbookClipboardTransfersReferencedAttachmentsAtomically() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let path = "resources/note.bin"
        let incomingBytes = Data([1, 4, 9, 16])
        let originalBytes = Data([2, 3, 5, 7])
        var branch = Topic(title: "Attached branch")
        branch.link = "xap:" + path
        var sourceBook = Workbook(sheets: [Sheet(root: Topic(title: "Source", children: [branch]))])
        sourceBook.resources = [path: incomingBytes, "resources/unused.bin": Data([99])]
        sourceBook.manifest["file-entries"] = .object([path: .object(["source-descriptor": .bool(true)])])
        let source = MindStore(workbook: sourceBook)
        source.selection = [branch.id]
        var destinationBook = Workbook(sheets: [Sheet(root: Topic(title: "Destination"))])
        destinationBook.resources = [path: originalBytes]
        destinationBook.manifest["file-entries"] = .array([.string("opaque destination"), .number(7)])
        let destination = MindStore(workbook: destinationBook)
        destination.selection = [destination.sheet.root.id]
        let before = destination.workbook
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        TopicClipboard.withPasteboard(pasteboard) {
            XCTAssertTrue(TopicClipboard.copy(from: source))
            TopicClipboard.paste(into: destination)
        }
        let first = try XCTUnwrap(destination.sheet.root.children.first)
        let link = try XCTUnwrap(first.link)
        XCTAssertTrue(link.hasPrefix("xap:"))
        let importedPath = String(link.dropFirst(4)).removingPercentEncoding ?? String(link.dropFirst(4))
        XCTAssertNotEqual(importedPath, path)
        XCTAssertEqual(destination.workbook.resources[path], originalBytes)
        XCTAssertEqual(destination.workbook.resources[importedPath], incomingBytes)
        XCTAssertNil(destination.workbook.resources["resources/unused.bin"])
        XCTAssertEqual(destination.workbook.resources.count, 2)
        XCTAssertEqual(destination.workbook.manifest, destinationBook.manifest,
                       "Opaque destination descriptor values must not be replaced by a synthesized map")
        let after = destination.workbook
        destination.undo()
        XCTAssertEqual(destination.workbook, before, "One undo removes both pasted topics and transferred bytes")
        XCTAssertFalse(destination.canUndo)
        destination.redo()
        XCTAssertEqual(destination.workbook, after)
        destination.selection = [destination.sheet.root.id]
        TopicClipboard.withPasteboard(pasteboard) { TopicClipboard.paste(into: destination) }
        let pasted = destination.sheet.root.children
        XCTAssertEqual(pasted.count, 2)
        XCTAssertEqual(Set(pasted.map(\.id)).count, 2)
        XCTAssertTrue(pasted.allSatisfy { $0.id != branch.id && $0.link == link })
        XCTAssertEqual(destination.workbook.resources, after.resources,
                       "Repeated paste reuses the prior remapped entry with identical bytes")
        XCTAssertEqual(source.workbook, sourceBook)
    }

    @MainActor func testLegacyNativeClipboardPayloadWithoutResourcesStillPastes() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let leaf = Topic(title: "Legacy leaf")
        let branch = Topic(title: "Legacy branch", children: [leaf])
        let relationship = Relationship(source: branch.id, target: leaf.id)
        let topics = try JSONSerialization.jsonObject(with: JSONEncoder().encode([branch]))
        let relationships = try JSONSerialization.jsonObject(with: JSONEncoder().encode([relationship]))
        let legacy = try JSONSerialization.data(withJSONObject: [
            "version": 1, "topics": topics, "relationships": relationships,
            "boundaries": [], "summaries": []
        ] as [String: Any])
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.setData(legacy, forType: NSPasteboard.PasteboardType("com.aexus.mindmap.selection")))
        var book = Workbook(sheets: [Sheet(root: Topic(title: "Destination"))])
        book.resources = ["resources/keep.bin": Data([42])]
        let store = MindStore(workbook: book)
        store.selection = [store.sheet.root.id]
        TopicClipboard.withPasteboard(pasteboard) { TopicClipboard.paste(into: store) }
        let copied = try XCTUnwrap(store.sheet.root.children.first)
        let copiedLeaf = try XCTUnwrap(copied.children.first)
        XCTAssertEqual(copied.title, branch.title)
        XCTAssertEqual(copiedLeaf.title, leaf.title)
        XCTAssertNotEqual(copied.id, branch.id)
        XCTAssertEqual(store.sheet.relationships.count, 1)
        XCTAssertEqual(store.sheet.relationships.first?.source, copied.id)
        XCTAssertEqual(store.sheet.relationships.first?.target, copiedLeaf.id)
        XCTAssertEqual(store.workbook.resources, book.resources)
        store.undo()
        XCTAssertEqual(store.workbook, book)
    }

    @MainActor private func unpaintedCanvas(size: CGSize) -> (NSWindow, MapCanvas, MindStore) {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1_440, height: 900),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 1_440, height: 900))
        window.contentView = container
        let canvas = MapCanvas(frame: CGRect(origin: .zero, size: size))
        container.addSubview(canvas)
        let children = (0..<8).map { _ in Topic(title: "Branch") }
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Central", children: children))]))
        canvas.store = store
        canvas.refresh()
        return (window, canvas, store)
    }

    @MainActor func testUnpaintedUserCameraSurvivesRetainedModeViewportChanges() async throws {
        let size = CGSize(width: 1_136, height: 731)
        let (window, canvas, store) = unpaintedCanvas(size: size)
        defer { canvas.store = nil; window.contentView = nil; window.close() }
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(canvas.window === window)
        XCTAssertFalse(canvas.initialFit)
        XCTAssertFalse(canvas.hasEstablishedCamera, "This reproduces interaction before the first hidden-window paint")
        canvas.zoom(by: 1.25, anchor: CGPoint(x: size.width / 2, y: size.height / 2))
        // The checkpoint includes a nonzero pan, as in the workspace replay.
        canvas.camera.translation.x += 37
        canvas.camera.translation.y -= 23
        let saved = canvas.snapshotMotionState()
        let zoom = store.zoom
        let identity = ObjectIdentifier(canvas)
        let book = store.workbook
        for mode in ["outline", "tasks", "pitch", "zen"] {
            store.workspaceMode = mode
            canvas.isHidden = true
            canvas.refresh()
            // Tasks/Presentation remove the inspector while retaining the map.
            let coveredSize = CGSize(width: mode == "outline" ? size.width : size.width + 288, height: size.height)
            canvas.setFrameSize(coveredSize)
            store.workspaceMode = "map"
            canvas.setFrameSize(size)
            canvas.isHidden = false
            canvas.refresh()
            let restored = canvas.snapshotMotionState()
            for key in ["presentationScale", "cameraTranslationX", "cameraTranslationY"] {
                XCTAssertEqual(restored[key], saved[key], "Returning from \(mode) changed \(key)")
            }
            XCTAssertEqual(ObjectIdentifier(canvas), identity)
            XCTAssertEqual(store.zoom, zoom)
            XCTAssertEqual(store.workbook, book)
            XCTAssertFalse(store.canUndo)
            XCTAssertFalse(window.isVisible)
        }
    }

    @MainActor func testUnpaintedInitialMeasurementsStillRefineFitAndExplicitFitStillWorks() async throws {
        let (window, canvas, _) = unpaintedCanvas(size: CGSize(width: 320, height: 240))
        defer { canvas.store = nil; window.contentView = nil; window.close() }
        let provisional = canvas.camera.scale
        XCTAssertFalse(canvas.hasEstablishedCamera)
        canvas.setFrameSize(CGSize(width: 1_136, height: 731))
        let fitted = canvas.camera.scale
        XCTAssertGreaterThan(fitted, provisional, "Unmanipulated launch proposals must still refine the initial fit")
        XCTAssertFalse(canvas.hasEstablishedCamera)
        canvas.zoom(by: 1.25, anchor: CGPoint(x: 568, y: 365.5))
        XCTAssertGreaterThan(canvas.camera.scale, fitted)
        canvas.fitWholeMap()
        XCTAssertEqual(canvas.camera.scale, fitted, "An explicit Fit remains authoritative after a gesture")
        canvas.setFrameSize(CGSize(width: 1_424, height: 731))
        XCTAssertEqual(canvas.camera.scale, fitted, "Later layout preserves an explicitly chosen fit")
        let replacement = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Another", children:
            (0..<8).map { _ in Topic(title: "Branch") }))]))
        canvas.store = replacement
        XCTAssertFalse(canvas.hasEstablishedCamera, "A different document starts a fresh measurement cycle")
        let replacementLarge = canvas.camera.scale
        canvas.setFrameSize(CGSize(width: 320, height: 240))
        XCTAssertLessThan(canvas.camera.scale, replacementLarge)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
    }

    @MainActor func testLargeVisibleMediaSurvivesTextLODWithoutDecodingClippedOrOverviewMedia() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        // Named AppKit colors cannot be written directly into every bitmap
        // representation: that produced model -1 conversion warnings and a
        // non-red fixture. Define both source components and storage in sRGB.
        let sourceSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let sourceContext = try XCTUnwrap(CGContext(data: nil, width: 16, height: 8,
            bitsPerComponent: 8, bytesPerRow: 16 * 4, space: sourceSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        let red = try XCTUnwrap(CGColor(colorSpace: sourceSpace, components: [1, 0, 0, 1]))
        sourceContext.setFillColor(red)
        sourceContext.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        sourceContext.flush()
        let sourceImage = try XCTUnwrap(sourceContext.makeImage())
        let encoded = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            encoded as CFMutableData, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, sourceImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let imageData = encoded as Data
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(imageData as CFData, nil))
        let decodedImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        // Validate the PNG in the same explicit sRGB byte space as the renderer
        // oracle. NSBitmapImageRep.colorAt adds an AppKit profile conversion and
        // is not an independent measurement of these output RGBA bytes.
        let decodedContext = try XCTUnwrap(CGContext(data: nil, width: 16, height: 8,
            bitsPerComponent: 8, bytesPerRow: 16 * 4, space: sourceSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        decodedContext.interpolationQuality = .none
        decodedContext.setBlendMode(.copy)
        decodedContext.draw(decodedImage, in: CGRect(x: 0, y: 0, width: 16, height: 8))
        decodedContext.flush()
        let sourcePixels = try XCTUnwrap(decodedContext.data).assumingMemoryBound(to: UInt8.self)
        let center = 4 * decodedContext.bytesPerRow + 8 * 4
        XCTAssertEqual(Array(UnsafeBufferPointer(start: sourcePixels.advanced(by: center), count: 4)),
                       [255, 0, 0, 255], "The encoded source PNG must decode to exact opaque sRGB red")

        func render(size: CGSize, zoom: CGFloat, clip: CGRect? = nil) throws -> (redPixels: Int, decoded: Bool) {
            var topic = Topic(title: "Media")
            topic.image = imageData
            topic.setImageDisplaySize(size, preservingAspectRatio: false)
            topic.style.fill = "#FFFFFF"
            topic.style.border = "#000000"
            let frame = CGRect(x: 0, y: 0, width: size.width + 30, height: size.height + 50)
            let canvas = MapCanvas(frame: .zero)
            canvas.camera.scale = zoom
            let node = CanvasNode(topic: topic, depth: 1, branch: 0, parent: nil,
                frame: frame, skeleton: .mindmap, outline: canvas.nodePath(frame, shape: topic.style.shape))
            let width = 1_280, height = 768
            let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 2 * zoom, y: -2 * zoom)
            if let clip { context.clip(to: clip) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            defer { NSGraphicsContext.restoreGraphicsState() }
            canvas.drawNode(node, selected: false, ctx: context)
            context.flush()
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            var redPixels = 0
            for index in stride(from: 0, to: context.bytesPerRow * height, by: 4) {
                if pixels[index] > 200, pixels[index + 1] < 30,
                   pixels[index + 2] < 30, pixels[index + 3] > 200 { redPixels += 1 }
            }
            return (redPixels, canvas.imageSources[topic.id] != nil)
        }

        let large = CGSize(width: 2_048, height: 1_024)
        let visible = try render(size: large, zoom: 0.25)
        XCTAssertGreaterThan(visible.redPixels, 10_000, "A large unselected image must remain visible below the text detail gate")
        XCTAssertTrue(visible.decoded)
        let titleOnly = try render(size: large, zoom: 0.25,
            clip: CGRect(x: 0, y: large.height + 20, width: large.width + 30, height: 30))
        XCTAssertEqual(titleOnly.redPixels, 0)
        XCTAssertFalse(titleOnly.decoded, "A dirty title row must not decode its clipped image")
        let tiny = try render(size: CGSize(width: 24, height: 24), zoom: 0.25)
        XCTAssertEqual(tiny.redPixels, 0)
        XCTAssertFalse(tiny.decoded)
        let overview = try render(size: large, zoom: 0.10)
        XCTAssertEqual(overview.redPixels, 0)
        XCTAssertFalse(overview.decoded, "Media must not expand the existing overview detail contract")
    }

    @MainActor func testImageCacheWeightIncludesDecodedRasterStorage() async throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: 128, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bitmapFormat: [], bytesPerRow: 128 * 4, bitsPerPixel: 32))
        let image = NSImage(size: CGSize(width: 128, height: 64))
        image.addRepresentation(bitmap)
        let encoded = 96
        XCTAssertGreaterThanOrEqual(CanvasImageCache.cost(of: image, encodedBytes: encoded),
                                    bitmap.bytesPerRow * bitmap.pixelsHigh + encoded)
        XCTAssertEqual(CanvasImageCache.cost(of: image, encodedBytes: Int.max), Int.max,
                       "Unrepresentable combined costs saturate instead of overflowing")
    }
}
