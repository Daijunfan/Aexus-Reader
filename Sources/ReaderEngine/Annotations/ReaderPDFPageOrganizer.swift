import AppKit
import SwiftUI
import PDFKit
import MarginCore

/// A row keeps its original document selection until a drag or menu action.
/// Normalization is done from the source media box, before PDFKit zoom or rotation.
struct ReaderPDFPageChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let page: Int
    var depth = 0
    var chapterID: String?
    var rects: [CodableRect] = []
    var excerptIDs: [String] = []
}

enum ReaderPDFPageSelections {
    static func normalized(_ rects: [CodableRect], media: CGRect?) -> [CodableRect] {
        rects.compactMap { value in
            if value.isNormalized, value.width > 0, value.height > 0, value.x >= 0, value.y >= 0,
               value.x + value.width <= 1, value.y + value.height <= 1 { return value }
            let raw: CGRect
            if value.isNormalized { raw = value.cgRect }
            else {
                guard let media, media.width > 0, media.height > 0 else { return nil }
                let r = value.cgRect.standardized
                raw = CGRect(x: (r.minX - media.minX) / media.width, y: (r.minY - media.minY) / media.height,
                             width: r.width / media.width, height: r.height / media.height)
            }
            let clipped = raw.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            return clipped.isNull || clipped.isEmpty ? nil : CodableRect(clipped, isNormalized: true)
        }
    }

    static func payload(_ choices: [ReaderPDFPageChoice], document: MarginDocument, toc: [TOCItem] = []) -> [VirtualPDFSelection] {
        guard document.format == .pdf else { return [] }
        let needsMedia = choices.contains { $0.rects.contains { !$0.isNormalized } }
        let source = needsMedia ? PDFDocument(url: URL(fileURLWithPath: document.filePath)) : nil
        let sections = choices.contains { $0.chapterID != nil } ? DocumentTOCEngine.chapterPageRanges(in: toc, pageCount: document.pageCount) : [:]
        return choices.compactMap { row in
            guard (0..<document.pageCount).contains(row.page) else { return nil }
            if let chapter = row.chapterID {
                let range = sections[chapter] ?? row.page...row.page
                return .init(documentID: document.id, firstPage: range.lowerBound, lastPage: range.upperBound, kind: .contents)
            }
            if !row.rects.isEmpty || !row.excerptIDs.isEmpty {
                let rects = normalized(row.rects, media: source?.page(at: row.page)?.bounds(for: .mediaBox))
                guard !rects.isEmpty || !row.excerptIDs.isEmpty else { return nil }
                return .init(documentID: document.id, firstPage: row.page, kind: .selection, rects: rects, excerptIDs: row.excerptIDs)
            }
            return .init(documentID: document.id, firstPage: row.page)
        }
    }

    @MainActor static func pending(_ selection: PendingReaderSelection, in store: MarginWorkspaceStore) -> VirtualPDFSelection? {
        guard let doc = store.database.getDocument(id: selection.documentID), doc.format == .pdf,
              let owner = store.readerAnnotationStudySetID else { return nil }
        let media = PDFDocument(url: URL(fileURLWithPath: doc.filePath))?.page(at: selection.pageIndex)?.bounds(for: .mediaBox)
        let regions = normalized(selection.pageRects, media: media)
        let matches = store.excerpts.filter { excerpt in
            guard excerpt.documentID == doc.id, excerpt.pageIndex == selection.pageIndex, excerpt.studySetID == owner else { return false }
            if let id = selection.existingExcerptID { return excerpt.id == id }
            return normalized(excerpt.rects, media: media).contains { r in
                regions.contains { let overlap = $0.cgRect.intersection(r.cgRect); return !overlap.isNull && !overlap.isEmpty }
            }
        }.map(\.id)
        guard !regions.isEmpty || !matches.isEmpty else { return nil }
        return .init(documentID: doc.id, firstPage: selection.pageIndex, kind: .selection, rects: regions, excerptIDs: matches)
    }
}

@MainActor
struct ReaderPDFPageOrganizer: View {
    @ObservedObject var store: MarginWorkspaceStore
    let document: MarginDocument
    let rows: [ReaderPDFPageChoice]
    let toc: [TOCItem]
    @State private var selected: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("重组书页").font(.headline)
                Spacer()
                Button("返回阅读") { store.isPDFPageOrganizerExpanded = false }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("reader.organizer.close")
            }.padding(12)
            Picker("来源", selection: $store.activeDrawerTab) {
                ForEach([ReaderDrawerTab.toc, .thumbnails, .bookmarks, .annotations, .excerpts], id: \.self) {
                    Text($0.displayTitle).tag($0)
                }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 12).padding(.bottom, 8)
            if rows.isEmpty {
                ContentUnavailableView("没有可选项目", systemImage: "doc.on.doc")
            } else {
                ReaderPDFOrganizerTable(rows: rows, selected: $selected, mode: store.activeDrawerTab,
                                        document: document, toc: toc, theme: store.theme,
                                        preserveColors: store.darkModePreserveImageColors)
            }
            Divider()
            HStack {
                Text(selected.isEmpty ? "按住 ⌘ 或 ⇧ 多选，可拖到标签页或 ＋。" : "已选 \(selected.count) 项").foregroundStyle(.secondary)
                Spacer()
                Menu("追加到标签页") {
                    ForEach(store.mountedDocuments.filter { $0.format == .pdf && !$0.isTrashed }) { target in
                        Button(target.title) { present(.append(target.id)) }
                    }
                }.fixedSize().disabled(selected.isEmpty)
                Button("新建重组文档") { present(.create) }
                    .keyboardShortcut(.return, modifiers: .command).disabled(selected.isEmpty)
                    .accessibilityIdentifier("reader.organizer.create")
            }.padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(store.palette.cardBackground.color)
        .onChange(of: store.activeDrawerTab) { _, _ in selected = [] }
        .onChange(of: document.id) { _, _ in selected = [] }
    }

    private func present(_ mode: VirtualPDFEditorRequest.Mode) {
        let items = ReaderPDFPageSelections.payload(rows.filter { selected.contains($0.id) }, document: document, toc: toc)
        if !items.isEmpty { store.virtualPDFEditorRequest = .init(mode: mode, selections: items) }
    }
}

@MainActor
struct ReaderPDFOrganizerTable: NSViewRepresentable {
    let rows: [ReaderPDFPageChoice]
    @Binding var selected: Set<String>
    let mode: ReaderDrawerTab
    let document: MarginDocument
    let toc: [TOCItem]
    let theme: ThemePreset
    let preserveColors: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.identifier = .init("reader.organizer.table")
        table.setAccessibilityLabel("可拖到文档标签的书页项目")
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.headerView = nil
        table.style = .inset
        let column = NSTableColumn(identifier: .init("source"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let changed = coordinator.lastRows != rows || coordinator.parent.mode != mode || coordinator.parent.theme != theme
            || coordinator.parent.preserveColors != preserveColors
        coordinator.parent = self
        coordinator.updating = true
        defer { coordinator.updating = false }
        table.rowHeight = mode == .thumbnails ? 52 : 30
        if changed {
            coordinator.lastRows = rows
            table.reloadData()
        } else if mode == .thumbnails {
            let visible = table.rows(in: table.visibleRect)
            if visible.length > 0, visible.location != NSNotFound {
                table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)), columnIndexes: [0])
            }
        }
        let indexes = IndexSet(rows.indices.filter { selected.contains(rows[$0].id) })
        if table.selectedRowIndexes != indexes { table.selectRowIndexes(indexes, byExtendingSelection: false) }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: ReaderPDFOrganizerTable
        var lastRows: [ReaderPDFPageChoice] = []
        var updating = false
        init(_ parent: ReaderPDFOrganizerTable) { self.parent = parent }
        func numberOfRows(in tableView: NSTableView) -> Int { parent.rows.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard parent.rows.indices.contains(row) else { return nil }
            let value = parent.rows[row]
            let text = NSTextField(labelWithString: value.title)
            text.lineBreakMode = .byTruncatingTail
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let page = NSTextField(labelWithString: "第 \(value.page + 1) 页")
            page.textColor = .secondaryLabelColor
            page.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.spacing = 8
            stack.edgeInsets = NSEdgeInsets(top: 2, left: CGFloat(8 + value.depth * 14), bottom: 2, right: 8)
            let mark = NSImageView()
            mark.widthAnchor.constraint(equalToConstant: 14).isActive = true
            mark.heightAnchor.constraint(equalToConstant: 14).isActive = true
            if tableView.selectedRowIndexes.contains(row) {
                mark.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
                mark.contentTintColor = tableView.window?.isKeyWindow == true ? .selectedControlTextColor : .controlAccentColor
            }
            mark.setAccessibilityElement(false)
            stack.addView(mark, in: .leading)
            if parent.mode == .thumbnails {
                let img = NSImageView()
                img.imageScaling = .scaleProportionallyUpOrDown
                img.widthAnchor.constraint(equalToConstant: 38).isActive = true
                img.image = ReaderPageThumbnailCache.shared.thumbnail(for: parent.document.filePath, pageIndex: value.page,
                    theme: parent.theme, preserveImageColors: parent.preserveColors)
                stack.addView(img, in: .leading)
            }
            stack.addView(text, in: .leading)
            if parent.mode != .thumbnails { stack.addView(page, in: .trailing) }
            return stack
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let chosen = Set(table.selectedRowIndexes.compactMap { parent.rows.indices.contains($0) ? parent.rows[$0].id : nil })
            let changed = chosen.symmetricDifference(parent.selected)
            parent.selected = chosen
            let indexes = IndexSet(parent.rows.indices.filter { changed.contains(parent.rows[$0].id) })
            if !indexes.isEmpty { table.reloadData(forRowIndexes: indexes, columnIndexes: [0]) }
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let indexes = tableView.selectedRowIndexes.contains(row) ? tableView.selectedRowIndexes : IndexSet(integer: row)
            guard indexes.first == row else { return nil }
            let choices = indexes.compactMap { parent.rows.indices.contains($0) ? parent.rows[$0] : nil }
            return VirtualPDFSelection.pasteboardItem(for: ReaderPDFPageSelections.payload(choices, document: parent.document, toc: parent.toc))
        }
    }
}
