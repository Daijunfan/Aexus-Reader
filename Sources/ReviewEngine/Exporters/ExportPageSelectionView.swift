import Foundation
import SwiftUI
import AppKit
import PDFKit
import MarginCore

private struct ExportPDFOutlineEntry: Identifiable, Sendable {
    let id: String
    let title: String
    let depth: Int
    let firstPage: Int
    let lastPage: Int
    let hasChildren: Bool

    var pageRange: ClosedRange<Int> { firstPage...lastPage }
}

private struct ExportPDFPageOverview: Sendable {
    let pageCount: Int
    let outline: [ExportPDFOutlineEntry]
    let annotatedPages: Set<Int>
    let outlineWasLimited: Bool
}

private enum ExportPDFPageLoadError: LocalizedError, Sendable {
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let title):
            return "无法读取「\(title)」的 PDF 页面。"
        }
    }
}

private struct ExportPDFPageLoadIdentity: Hashable {
    let documentID: String
    let filePath: String
    let originalFilePath: String?
    let studySetID: String?
    let databaseID: ObjectIdentifier?
}

private struct ExportPDFThumbnailIdentity: Hashable {
    let loaderID: UUID
    let pageNumber: Int
}

private enum ExportPDFSelectionState {
    case none, partial, all
}

/// Compute range selection from one sorted snapshot, rather than scanning every
/// page in every chapter whenever the outline redraws.
private struct ExportPDFSelectionSummary {
    let sortedPages: [Int]

    func state(in range: ClosedRange<Int>) -> ExportPDFSelectionState {
        let count = lowerBound(range.upperBound + 1) - lowerBound(range.lowerBound)
        if count == 0 { return .none }
        return count == range.upperBound - range.lowerBound + 1 ? .all : .partial
    }

    private func lowerBound(_ page: Int) -> Int {
        var low = 0
        var high = sortedPages.count
        while low < high {
            let middle = low + (high - low) / 2
            if sortedPages[middle] < page {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}

/// PDFKit objects remain inside this actor. Only value metadata and image bytes
/// cross to SwiftUI, and thumbnails are rendered on demand with a bounded cache.
private actor ExportPDFPageLoader {
    nonisolated let identity = UUID()
    private let sourceDocument: MarginDocument
    private let database: MarginDatabase?
    private let studySetID: String?
    private let filePath: String
    private var pdfDocument: PDFDocument?
    private var thumbnails: [Int: Data] = [:]
    private var thumbnailOrder: [Int] = []
    private let thumbnailLimit = 64
    private let maximumOutlineDepth = 64
    private let maximumVisitedNodes = 10_000

    init(document: MarginDocument, database: MarginDatabase?, studySetID: String?) {
        self.sourceDocument = document
        self.database = database
        self.studySetID = studySetID
        self.filePath = (document.filePath as NSString).expandingTildeInPath
    }

    private func loadedDocument() throws -> PDFDocument {
        if let pdfDocument { return pdfDocument }
        let url = URL(fileURLWithPath: filePath)
        guard let loaded = PDFDocument(url: url), loaded.pageCount > 0, !loaded.isLocked else {
            throw ExportPDFPageLoadError.unreadable(url.lastPathComponent)
        }
        pdfDocument = loaded
        return loaded
    }

    func overview() throws -> ExportPDFPageOverview {
        try Task.checkCancellation()
        let pdf = try loadedDocument()
        let native = try nativeTOC(in: pdf)
        var effectiveDocument = sourceDocument
        effectiveDocument.pageCount = pdf.pageCount
        let items: [TOCItem]
        if let database {
            items = MarginDocumentTOCResolver.resolve(
                sourceItems: native.items,
                for: effectiveDocument,
                database: database
            )
        } else {
            items = native.items
        }
        try Task.checkCancellation()
        let outline = try outlineEntries(from: items, pageCount: pdf.pageCount)
        return ExportPDFPageOverview(
            pageCount: pdf.pageCount,
            outline: outline.entries,
            annotatedPages: try annotatedPageNumbers(pageCount: pdf.pageCount),
            outlineWasLimited: native.limited || outline.limited
        )
    }

    private func nativeTOC(in pdf: PDFDocument) throws -> (items: [TOCItem], limited: Bool) {
        var visitedNodeCount = 0
        var limited = false

        func children(of parent: PDFOutline, depth: Int, path: String) throws -> [TOCItem] {
            try Task.checkCancellation()
            guard depth < maximumOutlineDepth else {
                if parent.numberOfChildren > 0 { limited = true }
                return []
            }
            var items: [TOCItem] = []
            for index in 0..<parent.numberOfChildren {
                try Task.checkCancellation()
                guard visitedNodeCount < maximumVisitedNodes else {
                    limited = true
                    break
                }
                visitedNodeCount += 1
                guard let child = parent.child(at: index) else { continue }
                let childPath = path.isEmpty ? "\(index)" : "\(path).\(index)"
                let descendants = try children(of: child, depth: depth + 1, path: childPath)
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                let destinationIndex = destination?.page.map { pdf.index(for: $0) }
                let validIndex = destinationIndex.flatMap { index -> Int? in
                    index != NSNotFound && index >= 0 && index < pdf.pageCount ? index : nil
                }
                // A grouping heading without its own destination can still select
                // its children, beginning at the first child's valid destination.
                guard let pageIndex = validIndex ?? descendants.first?.pageIndex else { continue }
                let proposedTitle = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                items.append(TOCItem(
                    id: "source-toc:\(sourceDocument.id):\(childPath)",
                    title: proposedTitle.isEmpty ? "第 \(pageIndex + 1) 页" : proposedTitle,
                    pageIndex: pageIndex,
                    level: depth,
                    children: descendants
                ))
            }
            return items
        }

        let items = try pdf.outlineRoot.map { try children(of: $0, depth: 0, path: "") } ?? []
        return (items, limited)
    }

    private func outlineEntries(
        from items: [TOCItem], pageCount: Int
    ) throws -> (entries: [ExportPDFOutlineEntry], limited: Bool) {
        var entries: [(id: String, title: String, depth: Int, page: Int)] = []
        var limited = false

        func append(_ items: [TOCItem], depth: Int, path: String) throws {
            try Task.checkCancellation()
            guard depth < maximumOutlineDepth else {
                if !items.isEmpty { limited = true }
                return
            }
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                guard entries.count < maximumVisitedNodes else {
                    limited = true
                    return
                }
                let itemPath = path.isEmpty ? "\(index)" : "\(path).\(index)"
                let page = min(max(item.pageIndex, 0), pageCount - 1) + 1
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                entries.append((
                    id: "\(item.id):\(itemPath)",
                    title: title.isEmpty ? "第 \(page) 页" : title,
                    depth: depth,
                    page: page
                ))
                try append(item.children, depth: depth + 1, path: itemPath)
            }
        }
        try append(items, depth: 0, path: "")

        // Each stack contains future entries no deeper than its threshold. A nearer
        // entry with an equal or greater page dominates a farther candidate, so the
        // remaining tail is the first later entry with a strictly greater page.
        // Every index is pushed/popped at most once per depth: O(64 * entries.count).
        var candidatesByDepth = Array(repeating: [Int](), count: maximumOutlineDepth)
        var boundaryPages = Array(repeating: pageCount + 1, count: entries.count)
        for index in entries.indices.reversed() {
            try Task.checkCancellation()
            let entry = entries[index]
            for maximumDepth in entry.depth..<maximumOutlineDepth {
                while let candidateIndex = candidatesByDepth[maximumDepth].last,
                      entries[candidateIndex].page <= entry.page {
                    candidatesByDepth[maximumDepth].removeLast()
                }
                if maximumDepth == entry.depth,
                   let candidateIndex = candidatesByDepth[maximumDepth].last {
                    boundaryPages[index] = entries[candidateIndex].page
                }
                candidatesByDepth[maximumDepth].append(index)
            }
        }

        var outline: [ExportPDFOutlineEntry] = []
        outline.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            outline.append(ExportPDFOutlineEntry(
                id: entry.id,
                title: entry.title,
                depth: entry.depth,
                firstPage: entry.page,
                lastPage: max(entry.page, boundaryPages[index] - 1),
                hasChildren: index + 1 < entries.count && entries[index + 1].depth > entry.depth
            ))
        }
        return (outline, limited)
    }

    private func annotatedPageNumbers(pageCount: Int) throws -> Set<Int> {
        guard let database else { return [] }
        var pages = Set<Int>()

        func include(_ indices: [Int]) throws {
            for index in indices {
                try Task.checkCancellation()
                if index >= 0 && index < pageCount { pages.insert(index + 1) }
            }
        }

        try include(database.listPDFExtendedNotes(documentID: sourceDocument.id, studySetID: studySetID ?? "").map(\.pageIndex))
        if let studySetID {
            try include(database.listExcerpts(
                studySetID: studySetID, documentID: sourceDocument.id
            ).map(\.pageIndex))
            try include(database.listAnnotations(
                studySetID: studySetID, documentID: sourceDocument.id
            ).map(\.pageIndex))
        } else {
            try include(database.listDocumentExcerpts(documentID: sourceDocument.id).map(\.pageIndex))
            try include(database.listDocumentAnnotations(documentID: sourceDocument.id).map(\.pageIndex))
            // Match standalone export: document-owned notes plus this document's
            // notes in every active study set, never notes from trashed study sets.
            for studySet in database.listStudySets(includeTrashed: false) {
                try Task.checkCancellation()
                try include(database.listExcerpts(
                    studySetID: studySet.id, documentID: sourceDocument.id
                ).map(\.pageIndex))
                try include(database.listAnnotations(
                    studySetID: studySet.id, documentID: sourceDocument.id
                ).map(\.pageIndex))
            }
        }
        return pages
    }

    func thumbnailData(pageIndex: Int) -> Data? {
        guard !Task.isCancelled else { return nil }
        if let cached = thumbnails[pageIndex] {
            thumbnailOrder.removeAll { $0 == pageIndex }
            thumbnailOrder.append(pageIndex)
            return cached
        }
        let data: Data? = autoreleasepool {
            guard let pdf = try? loadedDocument(),
                  let page = pdf.page(at: pageIndex),
                  let tiff = page.thumbnail(
                    of: NSSize(width: 224, height: 304), for: .cropBox
                  ).tiffRepresentation else { return nil }
            return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) ?? tiff
        }
        guard let data, !Task.isCancelled else { return nil }
        if thumbnailOrder.count >= thumbnailLimit {
            let oldest = thumbnailOrder.removeFirst()
            thumbnails.removeValue(forKey: oldest)
        }
        thumbnailOrder.append(pageIndex)
        thumbnails[pageIndex] = data
        return data
    }
}

@MainActor
struct ExportPageSelectionView: View {
    let document: MarginDocument
    let initialPageRange: String
    let palette: MarginThemePalette
    let database: MarginDatabase?
    let studySetID: String?
    let initiallySelectAnnotatedPages: Bool
    let onApply: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var loader: ExportPDFPageLoader?
    @State private var overview: ExportPDFPageOverview?
    @State private var selectedPages: Set<Int> = []
    @State private var showOutline = false
    @State private var showPageRange = false
    @State private var outlineSearch = ""
    @State private var collapsedOutlineIDs: Set<String> = []
    @State private var outlineExpanded = true
    @State private var rangeDraft = ""
    @State private var rangeError: String?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var selectionHint: String?

    init(
        document: MarginDocument,
        initialPageRange: String,
        palette: MarginThemePalette,
        database: MarginDatabase? = nil,
        studySetID: String? = nil,
        initiallySelectAnnotatedPages: Bool = false,
        onApply: @escaping (String) -> Void
    ) {
        self.document = document
        self.initialPageRange = initialPageRange
        self.palette = palette
        self.database = database
        self.studySetID = studySetID
        self.initiallySelectAnnotatedPages = initiallySelectAnnotatedPages
        self.onApply = onApply
    }

    private var loadIdentity: ExportPDFPageLoadIdentity {
        ExportPDFPageLoadIdentity(
            documentID: document.id,
            filePath: document.filePath,
            originalFilePath: document.originalFilePath,
            studySetID: studySetID,
            databaseID: database.map { ObjectIdentifier($0) }
        )
    }

    private var canApply: Bool {
        !isLoading && overview != nil && loadError == nil && !selectedPages.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            selectionToolbar
            Divider()
            pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let overview {
                Divider()
                HStack(spacing: 10) {
                    Text("已选择 \(selectedPages.count) / \(overview.pageCount) 页")
                        .monospacedDigit()
                    if let selectionHint {
                        Text(selectionHint)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .padding(.vertical, MarginTokens.Spacing.sm)
            }
        }
        .frame(width: 660, height: min(620, max(420, (NSScreen.main?.visibleFrame.height ?? 820) - 140)))
        .foregroundStyle(palette.primaryText.color)
        .background(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .task(id: loadIdentity) { await loadPages() }
    }

    private var header: some View {
        HStack {
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer(minLength: 0)
            Button("应用 (\(selectedPages.count))") { applySelection() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canApply)
        }
        .buttonStyle(.bordered)
        .overlay {
            VStack(spacing: 3) {
                Text("选择导出页面")
                    .font(MarginTokens.Typography.cardTitle)
                Text(document.title)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
            }
            .frame(maxWidth: 340)
            .allowsHitTesting(false)
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, 12)
        .background(palette.toolbarBackground.color)
    }

    private var selectionToolbar: some View {
        HStack(spacing: 8) {
            selectionChip("目录", enabled: overview != nil && !isLoading) {
                showPageRange = false
                showOutline.toggle()
            }
            .popover(isPresented: $showOutline, arrowEdge: .bottom) {
                if let overview { outlinePopover(overview: overview) }
            }
            selectionChip("全部页面", enabled: overview != nil && !isLoading) {
                if let overview {
                    selectedPages = Set(1...overview.pageCount)
                    selectionHint = nil
                }
            }
            selectionChip("页码范围", enabled: overview != nil && !isLoading) {
                showOutline = false
                rangeDraft = Self.rangeExpression(for: selectedPages)
                rangeError = nil
                showPageRange = true
            }
            .popover(isPresented: $showPageRange, arrowEdge: .bottom) {
                pageRangePopover
            }
            selectionChip(
                "标注", enabled: !isLoading && !(overview?.annotatedPages.isEmpty ?? true)
            ) {
                if let overview {
                    selectedPages = overview.annotatedPages
                    selectionHint = nil
                }
            }
            .help(database == nil ? "当前预览未载入笔记数据" : "选择当前导出范围内所有含摘录或批注的页面")
            selectionChip("清空", enabled: !isLoading && !selectedPages.isEmpty) {
                selectedPages.removeAll()
                selectionHint = nil
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, 12)
        .background(palette.toolbarBackground.color)
    }

    private func selectionChip(
        _ title: String, enabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(MarginTokens.Typography.cardBody)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(palette.segmentedTrack.color, in: Capsule())
                .overlay(Capsule().stroke(palette.cardBorder.color.opacity(0.55), lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    @ViewBuilder
    private var pageContent: some View {
        if isLoading {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在读取页面与目录…")
                    .font(MarginTokens.Typography.caption)
            }
        } else if let loadError {
            Text(loadError)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.statusDanger.color)
                .padding(MarginTokens.Spacing.lg)
        } else if let overview, let loader {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 132, maximum: 170), spacing: 16)],
                    spacing: 18
                ) {
                    ForEach(1...overview.pageCount, id: \.self) { page in
                        ExportPDFThumbnailCell(
                            pageNumber: page,
                            selected: selectedPages.contains(page),
                            loader: loader,
                            palette: palette
                        ) {
                            if !selectedPages.insert(page).inserted {
                                selectedPages.remove(page)
                            }
                            selectionHint = nil
                        }
                    }
                }
                .padding(MarginTokens.Spacing.lg)
            }
            .id(loader.identity)
        }
    }

    private func outlinePopover(overview: ExportPDFPageOverview) -> some View {
        let summary = ExportPDFSelectionSummary(sortedPages: selectedPages.sorted())
        return VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                Button("完成") { showOutline = false }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accent.color)
            }
            .overlay {
                Text("目录")
                    .font(MarginTokens.Typography.cardTitle)
                    .allowsHitTesting(false)
            }
            .padding(16)
            Divider()
            TextField("查找目录", text: $outlineSearch)
                .textFieldStyle(.roundedBorder)
                .padding(12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    outlineAllPagesRow(
                        pageCount: overview.pageCount,
                        state: summary.state(in: 1...overview.pageCount)
                    )
                    if outlineExpanded {
                        if overview.outline.isEmpty {
                            Text("此文档没有可用目录，请使用缩略图或页码范围选择页面。")
                                .font(MarginTokens.Typography.cardBody)
                                .foregroundStyle(palette.secondaryText.color)
                                .padding(16)
                        } else {
                            ForEach(visibleOutlineEntries(in: overview.outline)) { entry in
                                outlineRow(entry, state: summary.state(in: entry.pageRange))
                            }
                        }
                    }
                }
            }
            if overview.outlineWasLimited {
                Divider()
                Text("目录较长，部分层级未显示；仍可通过页码范围选择页面。")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(12)
            }
        }
        .frame(width: 380, height: 460)
        .foregroundStyle(palette.primaryText.color)
        .background(palette.cardBackground.color)
    }

    private func outlineAllPagesRow(pageCount: Int, state: ExportPDFSelectionState) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    togglePages(in: 1...pageCount, state: state)
                } label: {
                    HStack(spacing: 12) {
                        ExportPDFSelectionMark(state: state, palette: palette)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("全部页面").font(MarginTokens.Typography.cardTitle)
                            Text("第 1–\(pageCount) 页")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.secondaryText.color)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(selectionDescription(state))
                Button { outlineExpanded.toggle() } label: {
                    MarginMN4Icon(outlineExpanded ? .chevronDown : .chevronRight, size: 13)
                        .frame(width: 28, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(outlineExpanded ? "收起目录" : "展开目录")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider().padding(.leading, 48)
        }
    }

    private func outlineRow(
        _ entry: ExportPDFOutlineEntry, state: ExportPDFSelectionState
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    togglePages(in: entry.pageRange, state: state)
                } label: {
                    HStack(spacing: 12) {
                        ExportPDFSelectionMark(state: state, palette: palette)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title)
                                .font(MarginTokens.Typography.cardBody)
                                .lineLimit(2)
                            Text("第 \(entry.firstPage)–\(entry.lastPage) 页")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.secondaryText.color)
                        }
                        .padding(.leading, CGFloat(min(entry.depth, 8)) * 12)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entry.title)，第 \(entry.firstPage) 至 \(entry.lastPage) 页")
                .accessibilityValue(selectionDescription(state))
                if entry.hasChildren {
                    Button {
                        if !collapsedOutlineIDs.insert(entry.id).inserted {
                            collapsedOutlineIDs.remove(entry.id)
                        }
                    } label: {
                        MarginMN4Icon(
                            collapsedOutlineIDs.contains(entry.id) ? .chevronRight : .chevronDown,
                            size: 13
                        )
                        .frame(width: 28, height: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        collapsedOutlineIDs.contains(entry.id) ? "展开\(entry.title)" : "收起\(entry.title)"
                    )
                    .disabled(!outlineSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider().padding(.leading, 48)
        }
    }

    private func visibleOutlineEntries(in entries: [ExportPDFOutlineEntry]) -> [ExportPDFOutlineEntry] {
        let query = outlineSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return entries.filter { $0.title.localizedCaseInsensitiveContains(query) }
        }
        var visible: [ExportPDFOutlineEntry] = []
        var hiddenBelowDepth: Int?
        for entry in entries {
            if let depth = hiddenBelowDepth {
                if entry.depth > depth { continue }
                hiddenBelowDepth = nil
            }
            visible.append(entry)
            if entry.hasChildren && collapsedOutlineIDs.contains(entry.id) {
                hiddenBelowDepth = entry.depth
            }
        }
        return visible
    }

    private var pageRangePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("页码范围")
                .font(MarginTokens.Typography.cardTitle)
            TextField("例如：1,3,5-6", text: $rangeDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { applyPageRange() }
            Text("页码从 1 开始，可用逗号分隔多个页码，用短横线选择连续页面。")
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            if let rangeError {
                Text(rangeError)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
            }
            HStack {
                Button("取消") { showPageRange = false }
                Spacer(minLength: 0)
                Button("选择") { applyPageRange() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(rangeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 320)
        .foregroundStyle(palette.primaryText.color)
        .background(palette.cardBackground.color)
    }

    private func applyPageRange() {
        guard let overview else { return }
        let pages = AnnotatedPDFExporter.parseOneBasedPageRange(
            rangeDraft, maxPageCount: overview.pageCount
        )
        guard !pages.isEmpty else {
            rangeError = "请输入 1–\(overview.pageCount) 内的有效页码，例如 1,3,5-6。"
            return
        }
        selectedPages = Set(pages.map { $0 + 1 })
        selectionHint = nil
        rangeError = nil
        showPageRange = false
    }

    private func togglePages(in range: ClosedRange<Int>, state: ExportPDFSelectionState) {
        switch state {
        case .all: selectedPages.subtract(range)
        case .none, .partial: selectedPages.formUnion(range)
        }
        selectionHint = nil
    }

    private func selectionDescription(_ state: ExportPDFSelectionState) -> String {
        switch state {
        case .all: return "已选择"
        case .partial: return "部分选择"
        case .none: return "未选择"
        }
    }

    private func applySelection() {
        guard canApply else { return }
        let expression = Self.rangeExpression(for: selectedPages)
        guard !expression.isEmpty else { return }
        onApply(expression)
        dismiss()
    }

    private func loadPages() async {
        isLoading = true
        loadError = nil
        selectionHint = nil
        overview = nil
        selectedPages.removeAll()
        loader = nil
        showOutline = false
        showPageRange = false
        outlineSearch = ""
        collapsedOutlineIDs.removeAll()
        outlineExpanded = true
        rangeDraft = ""
        rangeError = nil

        let source = ExportPDFPageLoader(
            document: document, database: database, studySetID: studySetID
        )
        loader = source
        defer {
            if !Task.isCancelled, loader?.identity == source.identity {
                isLoading = false
            }
        }
        do {
            let loaded = try await source.overview()
            guard !Task.isCancelled, loader?.identity == source.identity else { return }
            overview = loaded
            if initiallySelectAnnotatedPages {
                selectedPages = loaded.annotatedPages
                if selectedPages.isEmpty {
                    selectionHint = "当前导出范围没有标注页，可使用其他方式选择。"
                }
            } else {
                let range = initialPageRange.trimmingCharacters(in: .whitespacesAndNewlines)
                if range.isEmpty {
                    selectedPages = Set(1...loaded.pageCount)
                } else {
                    let pages = AnnotatedPDFExporter.parseOneBasedPageRange(
                        range, maxPageCount: loaded.pageCount
                    )
                    selectedPages = Set(pages.map { $0 + 1 })
                    if pages.isEmpty {
                        selectionHint = "原页码范围无效，请重新选择需要导出的页面。"
                    }
                }
            }
        } catch {
            guard !Task.isCancelled, loader?.identity == source.identity else { return }
            loadError = error.localizedDescription
        }
    }

    private static func rangeExpression(for pages: Set<Int>) -> String {
        let sorted = pages.sorted()
        guard let first = sorted.first else { return "" }
        var intervals: [String] = []
        var start = first
        var end = first
        for page in sorted.dropFirst() {
            if page == end + 1 {
                end = page
            } else {
                intervals.append(start == end ? "\(start)" : "\(start)-\(end)")
                start = page
                end = page
            }
        }
        intervals.append(start == end ? "\(start)" : "\(start)-\(end)")
        return intervals.joined(separator: ", ")
    }
}

@MainActor
private struct ExportPDFSelectionMark: View {
    let state: ExportPDFSelectionState
    let palette: MarginThemePalette
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            switch state {
            case .all:
                MarginMN4Icon(.selectionCircleOn, size: size)
                    .foregroundStyle(palette.accent.color)
            case .none:
                MarginMN4Icon(.selectionCircleOff, size: size)
                    .foregroundStyle(palette.mutedText.color)
            case .partial:
                MarginMN4Icon(.selectionCircleOff, size: size)
                    .foregroundStyle(palette.accent.color)
                MarginMN4Icon(.minus, size: size * 0.48)
                    .foregroundStyle(palette.accent.color)
            }
        }
        .frame(width: size, height: size)
        .background(palette.cardBackground.color, in: Circle())
        .accessibilityHidden(true)
    }
}

@MainActor
private struct ExportPDFThumbnailCell: View {
    let pageNumber: Int
    let selected: Bool
    let loader: ExportPDFPageLoader
    let palette: MarginThemePalette
    let onSelect: () -> Void
    @State private var thumbnail: NSImage?
    @State private var activeThumbnailRequest: ExportPDFThumbnailIdentity?

    private var thumbnailIdentity: ExportPDFThumbnailIdentity {
        ExportPDFThumbnailIdentity(loaderID: loader.identity, pageNumber: pageNumber)
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 8) {
                ZStack {
                    Rectangle().fill(Color.white)
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                    } else {
                        MarginMN4Icon(.singleDocument, size: 28)
                            .foregroundStyle(palette.mutedText.color)
                    }
                }
                .frame(width: 112, height: 152)
                .overlay(Rectangle().stroke(palette.cardBorder.color, lineWidth: 0.5))
                .overlay(alignment: .topLeading) {
                    ExportPDFSelectionMark(state: selected ? .all : .none, palette: palette)
                        .offset(x: -6, y: -6)
                }
                Text("\(pageNumber)")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.primaryText.color)
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(pageNumber) 页")
        .accessibilityValue(selected ? "已选择" : "未选择")
        .task(id: thumbnailIdentity) {
            let request = thumbnailIdentity
            activeThumbnailRequest = request
            thumbnail = nil
            let data = await loader.thumbnailData(pageIndex: pageNumber - 1)
            guard !Task.isCancelled, activeThumbnailRequest == request else { return }
            thumbnail = data.flatMap { NSImage(data: $0) }
        }
        .onDisappear {
            activeThumbnailRequest = nil
            thumbnail = nil
        }
    }
}
