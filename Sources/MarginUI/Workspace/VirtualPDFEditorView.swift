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

    private var palette: MarginThemePalette { store.palette }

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
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(heading)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                if case .create = request.mode {
                    themedTextField(placeholder: "文档名称", text: $title)
                        .accessibilityIdentifier("virtualPDF.title")
                        .padding(.top, 4)
                } else if let target {
                    Text(target.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText.color)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(sources) { document in
                        Button {
                            sourceID = document.id
                        } label: {
                            if document.id == sourceID {
                                Label(document.title, systemImage: "checkmark")
                            } else {
                                Text(document.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(source?.title ?? "选择 PDF")
                            .font(.system(size: 12.5))
                            .foregroundStyle(source == nil ? palette.mutedText.color : palette.primaryText.color)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(palette.subtleSurface.color, in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
                }
                .menuStyle(.borderlessButton)
                .frame(minWidth: 148, maxWidth: .infinity)
                .accessibilityLabel("来源")
                .accessibilityIdentifier("virtualPDF.source")

                themedTextField(placeholder: "起始页", text: $start)
                    .frame(width: 68)
                    .accessibilityIdentifier("virtualPDF.start")
                themedTextField(placeholder: "结束页", text: $end)
                    .frame(width: 68)
                    .accessibilityIdentifier("virtualPDF.end")

                themedSecondaryButton("加入清单", disabled: source == nil) {
                    addPages()
                }
                .accessibilityIdentifier("virtualPDF.add")

                themedSecondaryButton("加入全篇", disabled: source == nil) {
                    guard let source, source.pageCount > 0 else { return }
                    add(.init(documentID: source.id, firstPage: 0, lastPage: source.pageCount - 1))
                }
            }
            .onChange(of: sourceID) { _, _ in
                start = "1"
                end = ""
            }

            Group {
                if pages.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 26, weight: .regular))
                            .foregroundStyle(palette.mutedText.color)
                        Text("选择 PDF 书页")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.primaryText.color)
                        Text("可从上方选择页码范围，或直接拖入书页缩略图")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    List(selection: $selectedPageIDs) {
                        ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                            pageRow(page, index: index, canRecover: recoverable.contains(page.id))
                                .tag(page.id)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
                                .listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(palette.cardBackground.color)
                    .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous))
                    .frame(minHeight: 210, idealHeight: 285, maxHeight: 380)
                    .accessibilityIdentifier("virtualPDF.order")
                }
            }
            .background(palette.cardBackground.color, in: RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                    .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
            )

            if let error {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                    Text(error)
                }
                .foregroundStyle(palette.statusDanger.color)
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.statusDanger.withOpacity(palette.isDark ? 0.16 : 0.09).color, in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
            }

            if !recoverable.isEmpty {
                HStack(spacing: 10) {
                    themedSecondaryButton("补入来源摘录与批注", disabled: selectedOldPages.isEmpty || saveTask != nil) {
                        save(recovering: recoverablePageIDs.intersection(selectedPageIDs))
                    }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .accessibilityIdentifier("virtualPDF.recoverSourceNotes")
                    Text(selectedOldPages.isEmpty ? "请先选择标有“可补入来源”的书页。" : "将补入所选 \(selectedOldPages.count) 页的来源内容。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText.color)
                }
            }

            WorkspaceHairline(.horizontal, palette: palette)

            HStack(spacing: 8) {
                Text("\(pages.count) 页")
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.secondaryText.color)
                if selectedPageIDs.count > 1 {
                    themedIconButton("chevron.up", disabled: false) {
                        shift(selectedPageIDs, by: -1)
                    }
                    .help("上移所选页面").accessibilityLabel("上移所选页面")
                    .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                    themedIconButton("chevron.down", disabled: false) {
                        shift(selectedPageIDs, by: 1)
                    }
                    .help("下移所选页面").accessibilityLabel("下移所选页面")
                    .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                }
                Spacer()
                if saveTask != nil {
                    ProgressView()
                        .controlSize(.small)
                        .tint(palette.accent.color)
                }
                themedSecondaryButton("取消", disabled: false) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    save()
                } label: {
                    Text(confirmTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.onAccentForeground.color.opacity(canSave ? 1 : 0.55))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            palette.accent.color.opacity(canSave ? 1 : 0.42),
                            in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .workspacePointingHand(canSave)
                .accessibilityIdentifier("virtualPDF.save")
            }
        }
        .padding(20)
        .frame(width: 580)
        .background(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .tint(palette.accent.color)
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

    private func themedTextField(placeholder: String, text: Binding<String>) -> some View {
        TextField(
            "",
            text: text,
            prompt: Text(placeholder).foregroundStyle(palette.mutedText.color)
        )
        .textFieldStyle(.plain)
        .font(.system(size: 12.5))
        .foregroundStyle(palette.primaryText.color)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(palette.subtleSurface.color, in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
    }

    private func themedSecondaryButton(_ title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(disabled ? palette.mutedText.color : palette.primaryText.color)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    palette.subtleSurface.color.opacity(disabled ? 0.65 : 1),
                    in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .strokeBorder(palette.cardBorder.color.opacity(disabled ? 0.6 : 1), lineWidth: MarginTokens.Stroke.hairline)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .workspacePointingHand(!disabled)
    }

    private func themedIconButton(_ systemImage: String, disabled: Bool, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(disabled ? palette.mutedText.color.opacity(0.45) : (tint ?? palette.secondaryText.color))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .workspacePointingHand(!disabled)
    }

    private var confirmTitle: String {
        switch request.mode {
        case .create: return "创建并打开"
        case .edit: return "保存页序"
        case .append: return "追加并打开"
        }
    }

    private func pageRow(_ page: VirtualPDFPage, index: Int, canRecover: Bool) -> some View {
        let isSelected = selectedPageIDs.contains(page.id)
        return HStack(spacing: 8) {
            Text("\(index + 1)").monospacedDigit()
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected ? palette.accent.color : palette.mutedText.color)
                .frame(width: 28, alignment: .trailing)
            Text(sources.first { $0.id == page.documentID }?.title ?? "来源不可用")
                .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(1)
            Spacer()
            if canRecover {
                Text("可补入来源")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.accent.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.selectionFill.color, in: Capsule())
            } else if let kind = page.sourceSelection?.kind, kind != .pages {
                Text(kind == .selection ? "选区原页" : "原页内容")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.subtleSurface.color, in: Capsule())
            }
            Text("原页 \(page.pageIndex + 1)").monospacedDigit()
                .font(.system(size: 11.5))
                .foregroundStyle(palette.secondaryText.color)
            themedIconButton("chevron.up", disabled: index == 0) {
                shift(selectedPageIDs.contains(page.id) ? selectedPageIDs : [page.id], by: -1)
            }
            .accessibilityLabel("上移第 \(index + 1) 页")
            themedIconButton("chevron.down", disabled: index + 1 == pages.count) {
                shift(selectedPageIDs.contains(page.id) ? selectedPageIDs : [page.id], by: 1)
            }
            .accessibilityLabel("下移第 \(index + 1) 页")
            themedIconButton("minus.circle", disabled: false, tint: palette.statusDanger.color.opacity(0.85)) {
                pages.removeAll { $0.id == page.id }
                selectedPageIDs.remove(page.id)
            }
            .accessibilityLabel("移除第 \(index + 1) 页")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(isSelected ? palette.selectionFill.color : Color.clear)
        )
        .contentShape(Rectangle())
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
