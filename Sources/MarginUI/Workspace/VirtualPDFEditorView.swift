import SwiftUI
import MarginCore

@MainActor
struct VirtualPDFEditorView: View {
    @ObservedObject var store: MarginWorkspaceStore
    let request: VirtualPDFEditorRequest
    @Environment(\.dismiss) private var dismiss

    @State private var sourceID: String?
    @State private var start = "1"
    @State private var end = ""
    @State private var title = ""
    @State private var target: MarginDocument?
    @State private var pages: [VirtualPDFPage] = []
    @State private var selectedPageIDs: Set<UUID> = []
    @State private var missingSourceNotes: Set<UUID> = []
    @State private var draftRoute: ActiveWorkspaceRoute?
    @State private var error: String?
    @State private var saveTask: Task<Void, Never>?

    private var sources: [MarginDocument] {
        store.documents.filter { $0.format == .pdf && !$0.isTrashed }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private var source: MarginDocument? { sources.first { $0.id == sourceID } }
    private var canSave: Bool { !pages.isEmpty && saveTask == nil }

    private var recoverablePageIDs: Set<UUID> {
        guard !missingSourceNotes.isEmpty else { return [] }
        return missingSourceNotes.intersection(pages.map(\.id))
    }

    private var heading: String {
        switch request.mode {
        case .create: return "重组为新文档"
        case .append: return "追加书页"
        case .edit: return "重组书页"
        }
    }

    var body: some View {
        let recoverable = recoverablePageIDs
        let selectedOldPages = recoverable.intersection(selectedPageIDs)
        VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.headline)
            if case .create = request.mode {
                TextField("文档名称", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("virtualPDF.title")
            } else if let target {
                Text(target.title).foregroundStyle(.secondary)
            }

            HStack {
                Picker("来源", selection: $sourceID) {
                    if sourceID == nil { Text("选择 PDF").tag(nil as String?) }
                    ForEach(sources) { document in
                        Text(document.title).tag(Optional(document.id))
                    }
                }
                .accessibilityIdentifier("virtualPDF.source")
                TextField("起始页", text: $start).frame(width: 74)
                    .accessibilityIdentifier("virtualPDF.start")
                TextField("结束页", text: $end).frame(width: 74)
                    .accessibilityIdentifier("virtualPDF.end")
                Button("加入清单") { addPages() }
                    .disabled(source == nil)
                    .accessibilityIdentifier("virtualPDF.add")
                Button("加入全篇") {
                    guard let source, source.pageCount > 0 else { return }
                    add(.init(documentID: source.id, firstPage: 0, lastPage: source.pageCount - 1))
                }
                .disabled(source == nil)
            }
            .onChange(of: sourceID) { _, _ in
                start = "1"
                end = ""
            }

            if pages.isEmpty {
                ContentUnavailableView("选择 PDF 书页", systemImage: "doc.on.doc")
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(selection: $selectedPageIDs) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                        pageRow(page, index: index, canRecover: recoverable.contains(page.id)).tag(page.id)
                    }
                }
                .listStyle(.bordered)
                .frame(minHeight: 210, idealHeight: 285, maxHeight: 380)
                .accessibilityIdentifier("virtualPDF.order")
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
            if !recoverable.isEmpty {
                HStack {
                    Button("补入来源摘录与批注") { save(recovering: recoverablePageIDs.intersection(selectedPageIDs)) }
                        .keyboardShortcut("r", modifiers: [.command, .option])
                        .disabled(selectedOldPages.isEmpty || saveTask != nil)
                        .accessibilityIdentifier("virtualPDF.recoverSourceNotes")
                    Text(selectedOldPages.isEmpty ? "请先选择标有“可补入来源”的书页。" : "将补入所选 \(selectedOldPages.count) 页的来源内容。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("\(pages.count) 页").foregroundStyle(.secondary)
                if selectedPageIDs.count > 1 {
                    Button { shift(selectedPageIDs, by: -1) } label: { Image(systemName: "chevron.up") }
                        .help("上移所选页面").accessibilityLabel("上移所选页面")
                        .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                    Button { shift(selectedPageIDs, by: 1) } label: { Image(systemName: "chevron.down") }
                        .help("下移所选页面").accessibilityLabel("下移所选页面")
                        .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                }
                Spacer()
                if saveTask != nil { ProgressView().controlSize(.small) }
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(confirmTitle) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .accessibilityIdentifier("virtualPDF.save")
            }
        }
        .padding(20)
        .frame(width: 565)
        .onDrop(of: [VirtualPDFSelection.dragType], isTargeted: nil) { providers in
            guard saveTask == nil else { return false }
            return VirtualPDFSelection.acceptOrderedDrop(providers) { additions in
                guard saveTask == nil else { return }
                do {
                    let service = MarginVirtualPDFService(database: store.database)
                    pages += try additions.flatMap { try service.pages(from: $0) }
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
        }
        .onAppear(perform: loadDraft)
        .onChange(of: store.activeRoute) { _, _ in
            if case .edit = request.mode, let target { refreshSourceRecovery(for: target) }
        }
        .onDisappear { saveTask?.cancel() }
    }

    private var confirmTitle: String {
        switch request.mode {
        case .create: return "创建并打开"
        case .edit: return "保存页序"
        case .append: return "追加并打开"
        }
    }

    private func pageRow(_ page: VirtualPDFPage, index: Int, canRecover: Bool) -> some View {
        HStack {
            Text("\(index + 1)").monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 35, alignment: .trailing)
            Text(sources.first { $0.id == page.documentID }?.title ?? "来源不可用")
                .lineLimit(1)
            Spacer()
            if canRecover {
                Text("可补入来源").font(.caption).foregroundStyle(.secondary)
            } else if let kind = page.sourceSelection?.kind, kind != .pages {
                Text(kind == .selection ? "选区原页" : "原页内容").font(.caption).foregroundStyle(.secondary)
            }
            Text("原页 \(page.pageIndex + 1)").monospacedDigit()
                .foregroundStyle(.secondary)
            Button {
                shift(selectedPageIDs.contains(page.id) ? selectedPageIDs : [page.id], by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(index == 0)
            .accessibilityLabel("上移第 \(index + 1) 页")
            Button {
                shift(selectedPageIDs.contains(page.id) ? selectedPageIDs : [page.id], by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(index + 1 == pages.count)
            .accessibilityLabel("下移第 \(index + 1) 页")
            Button {
                pages.removeAll { $0.id == page.id }
            } label: {
                Image(systemName: "minus.circle")
            }
            .accessibilityLabel("移除第 \(index + 1) 页")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("virtualPDF.page.\(index + 1)")
        .onDrag {
            let moving = selectedPageIDs.contains(page.id) ? pages.filter { selectedPageIDs.contains($0.id) } : [page]
            return NSItemProvider(object: moving.map { $0.id.uuidString }.joined(separator: "\n") as NSString)
        }
        .dropDestination(for: String.self) { values, _ in
            let ids = values.flatMap { $0.split(separator: "\n").compactMap { UUID(uuidString: String($0)) } }
            if let first = ids.first, let from = pages.firstIndex(where: { $0.id == first }) {
                move(from, to: index, selected: Set(ids))
                return true
            }
            return false
        }
        .disabled(saveTask != nil)
    }

    private func move(_ sourceIndex: Int, to targetIndex: Int, selected: Set<UUID>? = nil) {
        guard pages.indices.contains(sourceIndex), pages.indices.contains(targetIndex), sourceIndex != targetIndex else { return }
        let ids = selected ?? (selectedPageIDs.contains(pages[sourceIndex].id) ? selectedPageIDs : [pages[sourceIndex].id])
        let target = pages[targetIndex].id
        guard !ids.contains(target) else { return }
        let moving = pages.filter { ids.contains($0.id) }
        var remaining = pages.filter { !ids.contains($0.id) }
        guard let i = remaining.firstIndex(where: { $0.id == target }) else { return }
        remaining.insert(contentsOf: moving, at: sourceIndex < targetIndex ? i + 1 : i)
        pages = remaining
    }

    private func shift(_ ids: Set<UUID>, by direction: Int) {
        guard pages.count > 1 else { return }
        var ordered = pages
        for step in 0..<(ordered.count - 1) {
            let i = direction < 0 ? step + 1 : ordered.count - 2 - step
            let neighbor = i + direction
            if ids.contains(ordered[i].id) && !ids.contains(ordered[neighbor].id) { ordered.swapAt(i, neighbor) }
        }
        pages = ordered
    }

    private func loadDraft() {
        guard draftRoute == nil else { return }
        draftRoute = store.activeRoute
        switch request.mode {
        case .create:
            title = "重组文档"
        case .append(let id), .edit(let id):
            target = store.documents.first { $0.id == id && !$0.isTrashed }
            if target == nil { error = "目标文档已不可用" }
            if case .edit = request.mode, let target {
                pages = target.virtualPDF?.pages ?? []
                refreshSourceRecovery(for: target)
            }
        }
        if let first = request.selections.first {
            sourceID = first.documentID
            do {
                let service = MarginVirtualPDFService(database: store.database)
                pages += try request.selections.flatMap { try service.pages(from: $0) }
            } catch {
                self.error = error.localizedDescription
            }
        } else {
            sourceID = store.activeDocument?.format == .pdf ? store.activeDocument?.id : sources.first?.id
        }
    }

    private func refreshSourceRecovery(for document: MarginDocument) {
        guard let route = draftRoute, route == store.activeRoute else { missingSourceNotes = []; return }
        let owner: String?
        if case .studySet(let id) = route { owner = id } else { owner = nil }
        do {
            missingSourceNotes = try MarginVirtualPDFService(database: store.database)
                .recoverableSourceNoteIDs(in: document, studySetID: owner)
        } catch {
            missingSourceNotes = []
            self.error = error.localizedDescription
        }
    }

    private func addPages() {
        guard let source, let first = Int(start.trimmingCharacters(in: .whitespaces)), first > 0 else {
            error = "请输入有效的起始页码"
            return
        }
        let endText = end.trimmingCharacters(in: .whitespaces)
        guard let last = endText.isEmpty ? first : Int(endText), last >= first else {
            error = "结束页须大于或等于起始页"
            return
        }
        add(.init(documentID: source.id, firstPage: first - 1, lastPage: last - 1))
    }

    private func add(_ selection: VirtualPDFSelection) {
        do {
            pages.append(contentsOf: try MarginVirtualPDFService(database: store.database).pages(from: selection))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save(recovering occurrenceIDs: Set<UUID>? = nil) {
        guard canSave, occurrenceIDs?.isEmpty != true else { return }
        let capturedRoute = store.activeRoute
        guard draftRoute == capturedRoute else { error = "工作区已切换，请在当前文档重新打开重组清单"; return }
        let service = MarginVirtualPDFService(database: store.database)
        let input = pages
        let title = title
        let mode = request.mode
        let target = target
        let folder = store.selectedFolderID
        let study: String?
        if case .studySet(let id) = capturedRoute { study = id } else { study = nil }
        error = nil
        saveTask = Task { @MainActor in
            defer { saveTask = nil }
            do {
                try await store.flushPendingReaderProgress()
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) {
                    if let occurrenceIDs {
                        guard let target, case .edit = mode else { throw MarginVirtualPDFError.invalidOrder }
                        return try service.recoverSourceNotes(in: target, occurrenceIDs: occurrenceIDs, kind: .contents, studySetID: study)
                    }
                    switch mode {
                    case .create:
                        return try service.create(title: title, pages: input, folderID: folder, studySetID: study)
                    case .append:
                        guard let target else { throw MarginVirtualPDFError.invalidOrder }
                        return try service.append(input, to: target, studySetID: study)
                    case .edit:
                        guard let target else { throw MarginVirtualPDFError.invalidOrder }
                        return try service.replacePages(input, in: target, studySetID: study)
                    }
                }
                let document = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                if let occurrenceIDs {
                    store.reloadAll()
                    guard !Task.isCancelled else { return }
                    let updated = Dictionary(uniqueKeysWithValues: (document.virtualPDF?.pages ?? []).map { ($0.id, $0) })
                    pages = pages.map { updated[$0.id] ?? $0 }
                    self.target = document
                    refreshSourceRecovery(for: document)
                    store.showToast("已为所选 \(occurrenceIDs.count) 页补入来源内容")
                    return
                }
                guard !Task.isCancelled else { return }
                selectedPageIDs.removeAll()
                dismiss()
                if store.activeRoute == capturedRoute { store.isPDFPageOrganizerExpanded = false }
                store.showEditedVirtualPDF(document, from: capturedRoute)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
