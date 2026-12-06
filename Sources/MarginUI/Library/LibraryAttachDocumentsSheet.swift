import SwiftUI
import MarginCore

struct LibraryAttachDocumentsSheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let studySet: StudySet
    @Environment(\.dismiss) private var dismiss
    @State private var selectionChanges: [String: Bool] = [:]
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isSaving = false
    @State private var didSave = false
    @State private var isBlankNotebookPresented = false

    private var palette: MarginThemePalette { store.palette }
    private var currentStudySet: StudySet? {
        store.studySets.first { $0.id == studySet.id }
    }
    private var isStudySetAvailable: Bool {
        currentStudySet.map { !$0.isTrashed } ?? false
    }
    private var activeDocuments: [MarginDocument] {
        store.documents.filter { !$0.isTrashed }
    }
    private var visibleDocuments: [MarginDocument] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return activeDocuments }
        return activeDocuments.filter { document in
            document.title.localizedStandardContains(query)
                || (document.filePath as NSString).lastPathComponent.localizedStandardContains(query)
                || document.tags.contains { $0.localizedStandardContains(query) }
        }
    }
    private var selectedDocIDs: Set<String> {
        var selected = Set((currentStudySet ?? studySet).documentIDs)
        for (id, isSelected) in selectionChanges {
            if isSelected {
                selected.insert(id)
            } else {
                selected.remove(id)
            }
        }
        return selected
    }

    var body: some View {
        let theme = MN4LibraryTheme(palette: palette)
        let documents = visibleDocuments
        let selectedIDs = selectedDocIDs
        let availableIDs = Set(activeDocuments.map(\.id))
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryDocuments, size: 16, lineWidth: 1.55)
                    .foregroundStyle(palette.secondaryText.color)
                Text("管理关联文档 — \((currentStudySet ?? studySet).title)")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
            }

            if !isStudySetAvailable {
                Text("学习集已删除或移入回收站，无法修改关联文档")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.statusDanger.color)
            }

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                HStack(spacing: 6) {
                    MarginMN4Icon(.search, size: 14, lineWidth: 1.55)
                        .foregroundStyle(isSearchFocused ? palette.accent.color : palette.mutedText.color)
                    TextField("搜索文档名称、文件名或标签", text: $searchText)
                        .textFieldStyle(.plain)
                        .focused($isSearchFocused)
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.primaryText.color)
                        .onSubmit {}
                }
                .mn4DialogFieldSurface(palette: palette, isFocused: isSearchFocused)

                Text("已选 \(selectedIDs.intersection(availableIDs).count) / \(availableIDs.count) 份文档")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)

                ScrollView {
                    LazyVStack(spacing: 0) {
                        if documents.isEmpty {
                            Text(availableIDs.isEmpty
                                 ? "当前书库暂无可用文档，点击左下角导入本地文档"
                                 : "没有匹配的文档，已选文档会保留")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                                .padding(MarginTokens.Spacing.xxl)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(documents) { document in
                                LibraryDocumentSelectionRow(
                                    document: document,
                                    isSelected: selectedIDs.contains(document.id),
                                    palette: palette
                                ) {
                                    selectionChanges[document.id] = !selectedDocIDs.contains(document.id)
                                }
                            }
                        }
                    }
                }
                .frame(height: 204)
                .mn4DialogInsetSurface(palette: palette)
            }

            HStack {
                Button(action: importDocuments) {
                    HStack(spacing: 4) {
                        MarginMN4Icon(.importDocument, size: 13.5, lineWidth: 1.5)
                        Text("导入本地文档…")
                            .font(MarginTokens.Typography.toolbarItem())
                    }
                    .foregroundStyle(palette.accent.color)
                }
                .buttonStyle(.plain)
                .workspacePointingHand(isStudySetAvailable)
                .disabled(!isStudySetAvailable || isSaving || didSave)

                Button {
                    isBlankNotebookPresented = true
                } label: {
                    Text("新建笔记本…")
                        .font(MarginTokens.Typography.toolbarItem())
                        .foregroundStyle(palette.accent.color)
                }
                .buttonStyle(.plain)
                .workspacePointingHand(isStudySetAvailable)
                .disabled(!isStudySetAvailable || isSaving || didSave)
                .accessibilityIdentifier("library.attachDocuments.createBlankNotebook")

                Spacer()

                MN4DialogActionButtons(
                    confirmTitle: "完成",
                    theme: theme,
                    isConfirmEnabled: isStudySetAvailable && !isSaving && !didSave,
                    usesDefaultActionShortcut: !isSearchFocused,
                    onCancel: { dismiss() },
                    onConfirm: save
                )
            }
        }
        .mn4ModalSheetSurface(palette: palette, width: 432)
        .sheet(isPresented: $isBlankNotebookPresented) {
            LibraryBlankNotebookSheet(
                store: store,
                folderID: (currentStudySet ?? studySet).folderID
            ) { document in
                guard isStudySetAvailable, !isSaving, !didSave else { return }
                selectionChanges[document.id] = true
                searchText = ""
            }
        }
    }

    private func importDocuments() {
        guard isStudySetAvailable, !isSaving, !didSave else { return }
        // Importing belongs to the library. Association changes remain a draft until Done.
        LibraryImportExportCoordinator.presentImportPanel(
            store: store,
            intoFolderID: (currentStudySet ?? studySet).folderID,
            revealInLibrary: false,
            onImported: { imported in
                guard isStudySetAvailable, !isSaving, !didSave else { return }
                let importedIDs = Set(imported.map(\.id)).intersection(activeDocuments.map(\.id))
                for id in importedIDs { selectionChanges[id] = true }
                if !importedIDs.isEmpty { searchText = "" }
            }
        )
    }

    private func save() {
        guard !isSaving, !didSave else { return }
        isSaving = true
        defer { isSaving = false }
        let documents = activeDocuments
        let database = store.database
        do {
            let saved = try database.inTransaction { () -> Bool in
                guard var fresh = database.getStudySet(id: studySet.id), !fresh.isTrashed else {
                    return false
                }
                let previousIDs = fresh.documentIDs
                let previousActiveID = fresh.activeDocumentID
                var seen = Set<String>()
                // Apply only explicit choices to the latest record. Untouched external
                // additions/removals and links hidden by the current filter are preserved.
                var mergedIDs = fresh.documentIDs.filter { id in
                    guard selectionChanges[id] != false else { return false }
                    return seen.insert(id).inserted
                }
                for document in documents where selectionChanges[document.id] == true {
                    guard !seen.contains(document.id),
                          let current = database.getDocument(id: document.id),
                          !current.isTrashed else { continue }
                    seen.insert(document.id)
                    mergedIDs.append(document.id)
                }
                fresh.documentIDs = mergedIDs

                func isReadableDocument(_ id: String) -> Bool {
                    guard let document = database.getDocument(id: id) else { return false }
                    return !document.isTrashed
                }
                if fresh.activeDocumentID.map({ mergedIDs.contains($0) && isReadableDocument($0) }) != true {
                    fresh.activeDocumentID = mergedIDs.first(where: isReadableDocument)
                }
                if fresh.documentIDs != previousIDs || fresh.activeDocumentID != previousActiveID {
                    try database.upsertStudySet(fresh)
                }
                return true
            }
            guard saved else {
                store.showToast("学习集已删除或移入回收站，无法保存关联文档")
                return
            }
            didSave = true
            store.reloadAll()
            dismiss()
        } catch {
            store.showToast("保存关联文档失败：\(error.localizedDescription)")
        }
    }
}
