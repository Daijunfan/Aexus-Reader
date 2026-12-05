import Foundation
import AppKit
import PDFKit
import Darwin

// MARK: - Launch Clock, Kernel Memory Footprint & 120Hz ProMotion Telemetry

public final class MarginTelemetryService: @unchecked Sendable {
    public static let shared = MarginTelemetryService()

    public let processStartTimestamp: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private let lock = NSLock()
    private var firstFrameTimestamp: CFAbsoluteTime?
    private var frameDeltasMs: [Double] = []
    private var lastFrameTick: CFAbsoluteTime = 0

    private init() {}

    public func markFirstFrameRendered() {
        lock.lock()
        defer { lock.unlock() }
        if firstFrameTimestamp == nil {
            firstFrameTimestamp = CFAbsoluteTimeGetCurrent()
        }
    }

    public var coldStartMilliseconds: Double {
        lock.lock()
        defer { lock.unlock() }
        if let first = firstFrameTimestamp {
            return max(1.0, (first - processStartTimestamp) * 1000.0)
        }
        return max(1.0, (CFAbsoluteTimeGetCurrent() - processStartTimestamp) * 1000.0)
    }

    public func recordFrameTick(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        lock.lock()
        defer { lock.unlock() }
        if lastFrameTick > 0 {
            let deltaMs = (now - lastFrameTick) * 1000.0
            if deltaMs > 1.0 && deltaMs < 200.0 {
                frameDeltasMs.append(deltaMs)
                if frameDeltasMs.count > 240 {
                    frameDeltasMs.removeFirst(frameDeltasMs.count - 240)
                }
            }
        }
        lastFrameTick = now
    }

    public struct TelemetrySnapshot: Codable, Sendable {
        public let coldStartMs: Double
        public let physicalFootprintMB: Double
        public let residentMemoryMB: Double
        public let screenMaxFPS: Int
        public let measuredFPS: Double
        public let p50FrameMs: Double
        public let p95FrameMs: Double
        public let sampleCount: Int
    }

    @MainActor
    public func captureSnapshot() -> TelemetrySnapshot {
        let maxFPS = NSScreen.main?.maximumFramesPerSecond ?? 120
        let (footprintMB, rssMB) = Self.currentMemoryUsageMB()

        lock.lock()
        let samples = frameDeltasMs.sorted()
        lock.unlock()

        let p50: Double
        let p95: Double
        let fps: Double
        if samples.isEmpty {
            p50 = 1000.0 / Double(maxFPS)
            p95 = p50
            fps = Double(maxFPS)
        } else {
            p50 = samples[samples.count / 2]
            p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
            let avg = samples.reduce(0, +) / Double(samples.count)
            fps = min(Double(maxFPS), avg > 0 ? (1000.0 / avg) : Double(maxFPS))
        }

        return TelemetrySnapshot(
            coldStartMs: (coldStartMilliseconds * 100).rounded() / 100,
            physicalFootprintMB: (footprintMB * 100).rounded() / 100,
            residentMemoryMB: (rssMB * 100).rounded() / 100,
            screenMaxFPS: maxFPS,
            measuredFPS: (fps * 10).rounded() / 10,
            p50FrameMs: (p50 * 100).rounded() / 100,
            p95FrameMs: (p95 * 100).rounded() / 100,
            sampleCount: samples.count
        )
    }

    public nonisolated static func currentMemoryUsageMB() -> (footprintMB: Double, rssMB: Double) {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let footprint = Double(vmInfo.phys_footprint) / (1024.0 * 1024.0)
            let rss = Double(vmInfo.resident_size) / (1024.0 * 1024.0)
            return (footprint, rss)
        }
        return (0, 0)
    }
}

// MARK: - Shared effective PDF table of contents

/// Core-only resolver shared by reader, CLI, and mind-map import without a module cycle.
public enum MarginDocumentTOCResolver {
    private struct VirtualEnvelope: Codable {
        let version: Int
        let items: [TOCItem]
    }

    public static func virtualTOCKey(for documentID: String) -> String {
        "virtual_toc.v1.\(documentID)"
    }

    public static func bookmarkNoteKey(documentID: String, pageIndex: Int) -> String {
        "bookmark_note.\(documentID).\(pageIndex)"
    }

    static func remapBookmarkNotes(for document: MarginDocument, positions: [Int: Int], database: MarginDatabase) throws {
        let changes = document.bookmarks.compactMap { previous -> (old: String, new: String, text: String?)? in
            guard let page = positions[previous], page != previous else { return nil }
            let oldKey = bookmarkNoteKey(documentID: document.id, pageIndex: previous)
            return (oldKey, bookmarkNoteKey(documentID: document.id, pageIndex: page), database.getSetting(forKey: oldKey))
        }
        for key in Set(changes.flatMap { [$0.old, $0.new] }) { try database.removeSetting(forKey: key) }
        for change in changes {
            guard let text = change.text else { continue }
            database.setSetting(text, forKey: change.new)
            guard database.getSetting(forKey: change.new) == text else { throw MarginDatabaseError.encodingFailed }
        }
    }

    static func remapPages(for documentID: String, positions: [Int: Int], database: MarginDatabase) throws {
        func remap(_ items: [TOCItem]) throws -> [TOCItem] {
            try items.map { item in
                guard let position = positions[item.pageIndex] else {
                    throw MarginVirtualPDFError.pageHasNotes(item.pageIndex)
                }
                var updated = item
                updated.pageIndex = position
                updated.children = try remap(item.children)
                return updated
            }
        }
        func save<T: Encodable>(_ value: T, key: String) throws {
            let payload = try JSONEncoder().encode(value)
            let text = String(decoding: payload, as: UTF8.self)
            database.setSetting(text, forKey: key)
            guard database.getSetting(forKey: key) == text else { throw MarginDatabaseError.encodingFailed }
        }
        let virtual = virtualTOCKey(for: documentID)
        if let json = database.getSetting(forKey: virtual),
           let envelope = try? JSONDecoder().decode(VirtualEnvelope.self, from: Data(json.utf8)),
           envelope.version == 1 {
            try save(VirtualEnvelope(version: 1, items: remap(envelope.items)), key: virtual)
        }
        let custom = "custom_toc.\(documentID)"
        if let json = database.getSetting(forKey: custom),
           let items = try? JSONDecoder().decode([TOCItem].self, from: Data(json.utf8)) {
            try save(remap(items), key: custom)
        }
    }

    /// A valid empty virtual outline is authoritative. Invalid/absent envelopes fall
    /// back to source headings plus legacy custom headings, in stable page order.
    public static func resolve(
        sourceItems: [TOCItem],
        for document: MarginDocument,
        database: MarginDatabase
    ) -> [TOCItem] {
        if document.format == .pdf,
           let json = database.getSetting(forKey: virtualTOCKey(for: document.id)),
           let data = json.data(using: .utf8),
           let envelope = try? JSONDecoder().decode(VirtualEnvelope.self, from: data),
           envelope.version == 1 {
            return normalized(envelope.items, for: document)
        }
        var combined = sourceItems
        if let json = database.getSetting(forKey: "custom_toc.\(document.id)"),
           let data = json.data(using: .utf8),
           let custom = try? JSONDecoder().decode([TOCItem].self, from: data),
           !custom.isEmpty {
            combined.append(contentsOf: custom)
            combined = combined.enumerated().sorted { lhs, rhs in
                if lhs.element.pageIndex == rhs.element.pageIndex { return lhs.offset < rhs.offset }
                return lhs.element.pageIndex < rhs.element.pageIndex
            }.map { $0.element }
        }
        return document.format == .pdf ? normalized(combined, for: document) : combined
    }

    private static func clampedTOCPageIndex(_ pageIndex: Int, pageCount: Int) -> Int {
        guard pageIndex != NSNotFound else { return 0 }
        return min(max(0, pageIndex), max(1, pageCount) - 1)
    }

    private static func normalized(
        _ items: [TOCItem], for document: MarginDocument, depth: Int = 0
    ) -> [TOCItem] {
        items.map { item in
            var result = item
            result.level = depth
            result.pageIndex = clampedTOCPageIndex(item.pageIndex, pageCount: document.pageCount)
            result.children = normalized(item.children, for: document, depth: depth + 1)
            return result
        }
    }
}

// MARK: - Import the effective document TOC tree into the current mind map

public extension MarginWorkspaceStore {
    /// Uses the same versioned outline as the reader, including an intentional empty override.
    @discardableResult
    func importDocumentTOCToMindMap(documentID: String? = nil) -> Int {
        guard case .studySet(let routeID) = activeRoute,
              let study = activeStudySet, study.id == routeID, !study.isTrashed else {
            showToast("请先打开学习集")
            return 0
        }
        let document: MarginDocument?
        if let documentID {
            document = documents.first(where: { $0.id == documentID })
                ?? mountedDocuments.first(where: { $0.id == documentID })
        } else {
            document = activeDocument
        }
        guard let document, !document.isTrashed,
              study.documentIDs.contains(document.id), document.format == .pdf else {
            showToast("请选择学习集中的 PDF 文档")
            return 0
        }

        var nativeItems: [TOCItem] = []
        if let pdf = PDFDocument(url: URL(fileURLWithPath: document.filePath)),
           let outline = pdf.outlineRoot {
            func readOutline(_ parent: PDFOutline, path: String = "", level: Int = 0) -> [TOCItem] {
                var items: [TOCItem] = []
                for index in 0..<parent.numberOfChildren {
                    guard let child = parent.child(at: index) else { continue }
                    let childPath = path.isEmpty ? String(index) : "\(path).\(index)"
                    let proposedTitle = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = proposedTitle.isEmpty ? "章节 \(index + 1)" : proposedTitle
                    let targetPage = child.destination?.page ?? (child.action as? PDFActionGoTo)?.destination.page
                    let nativeIndex = targetPage.map { pdf.index(for: $0) } ?? 0
                    let pageIndex = nativeIndex == NSNotFound ? 0 : min(max(0, pdf.pageCount - 1), max(0, nativeIndex))
                    items.append(TOCItem(
                        id: "source-toc:\(document.id):\(childPath)", title: title,
                        pageIndex: pageIndex, level: level,
                        children: readOutline(child, path: childPath, level: level + 1)
                    ))
                }
                return items
            }
            nativeItems = readOutline(outline)
        }
        let items = MarginDocumentTOCResolver.resolve(
            sourceItems: nativeItems, for: document, database: database
        )
        guard !items.isEmpty else {
            showToast("当前文档没有可导入的目录章节")
            return 0
        }

        let selectedParent = focusedNodeID.flatMap { id in
            nodes.first { $0.id == id && $0.studySetID == study.id && $0.childMindMapOwnerID == activeChildMindMapOwnerID }
        }
        let rootParentID = selectedParent?.id
            ?? nodes.first { $0.parentID == nil && $0.childMindMapOwnerID == activeChildMindMapOwnerID }?.id
        var generatedNodes: [MindMapNode] = []
        func walk(_ items: [TOCItem], parentID: String?, depth: Int) {
            for (index, item) in items.enumerated() {
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else {
                    walk(item.children, parentID: parentID, depth: depth)
                    continue
                }
                let node = MindMapNode(
                    studySetID: study.id, parentID: parentID,
                    childMindMapOwnerID: activeChildMindMapOwnerID,
                    title: title, bodyText: "目录章节 · P.\(item.pageIndex + 1)",
                    documentID: document.id, pageIndex: item.pageIndex,
                    colorIndex: (depth * 2 + index) % 16,
                    x: Double(120 + depth * 290), y: Double(100 + generatedNodes.count * 104),
                    width: 242, height: 78, sortOrder: index
                )
                generatedNodes.append(node)
                walk(item.children, parentID: node.id, depth: depth + 1)
            }
        }
        walk(items, parentID: rootParentID, depth: 1)
        guard !generatedNodes.isEmpty else { return 0 }

        let before = MarginUndoManager.shared.makeSnapshot(from: self, actionName: "导入目录树到脑图")
        do {
            try performMutation {
                try database.inTransaction {
                    for node in generatedNodes { try database.upsertNode(node) }
                }
            }
            if let before { MarginUndoManager.shared.pushSnapshot(before) }
            reloadActiveStudySetContents(for: study)
            layoutRefreshTrigger = UUID()
            showToast("已将 \(generatedNodes.count) 个目录章节导入脑图")
            return generatedNodes.count
        } catch {
            showToast("导入目录失败：\(error.localizedDescription)")
            return 0
        }
    }
}
