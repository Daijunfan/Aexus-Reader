import Foundation
import SwiftUI
import MarginCore

struct LibraryNewStudySetSheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let initialSelectedDocIDs: Set<String>
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @FocusState private var isNameFocused: Bool
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var selectedDocIDs: Set<String> = []
    @State private var layoutStyle: MindMapLayoutStyle = .treeRight
    @State private var selectedCoverIndex: Int = 0
    @State private var openNow: Bool = true
    @State private var hasInitialized = false
    @State private var isCreating = false
    @State private var didCreate = false

    private var palette: MarginThemePalette { store.palette }

    private var availableDocs: [MarginDocument] {
        store.documents.filter { !$0.isTrashed }
    }

    private var visibleDocs: [MarginDocument] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return availableDocs }
        return availableDocs.filter { document in
            document.title.localizedStandardContains(query)
                || (document.filePath as NSString).lastPathComponent.localizedStandardContains(query)
                || document.tags.contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        let theme = MN4LibraryTheme(palette: palette)
        let documents = visibleDocs
        let availableIDs = Set(availableDocs.map(\.id))
        let visibleIDs = Set(documents.map(\.id))
        let isFiltering = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryStudySets, size: 18, lineWidth: 1.60)
                    .foregroundStyle(palette.secondaryText.color)
                Text("新建学习集")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("学习集名称")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)

                TextField("未命名学习集", text: $title)
                    .textFieldStyle(.plain)
                    .focused($isNameFocused)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .mn4DialogFieldSurface(palette: palette, isFocused: isNameFocused)
                    .onSubmit { createStudySetAndDismiss() }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("精装封面色系")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)

                HStack(spacing: MarginTokens.Spacing.sm) {
                    ForEach(MN4StudySetCoverColorPreference.presets) { preset in
                        let active = (selectedCoverIndex == preset.id)
                        let coverPalette = palette.studySetCoverPalette(index: preset.id)
                        Button {
                            selectedCoverIndex = preset.id
                        } label: {
                            HStack(spacing: 6) {
                                HStack(spacing: 0) {
                                    Rectangle()
                                        .fill(coverPalette.spine.color)
                                        .frame(width: 5)
                                    LinearGradient(
                                        colors: [coverPalette.topFill.color, coverPalette.bottomFill.color],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                }
                                .frame(width: 18, height: 22)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .strokeBorder(coverPalette.plateBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                                )

                                Text(preset.title)
                                    .font(active ? MarginTokens.Typography.sectionHeader : MarginTokens.Typography.caption)
                                    .foregroundStyle(active ? palette.accent.color : palette.secondaryText.color)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(active ? palette.sidebarSelectionPill.color : palette.subtleSurface.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(
                                        active ? palette.accent.withOpacity(0.45).color : palette.cardBorder.withOpacity(0.50).color,
                                        lineWidth: MarginTokens.Stroke.hairline
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .workspacePointingHand()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("默认脑图结构")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)

                HStack(spacing: MarginTokens.Spacing.xs) {
                    ForEach(MindMapLayoutStyle.allCases, id: \.self) { style in
                        LibrarySheetSelectionPill(
                            title: style.displayTitle,
                            isSelected: layoutStyle == style,
                            palette: palette,
                            expands: true,
                            height: 26
                        ) { layoutStyle = style }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Text("关联文档（已选 \(selectedDocIDs.intersection(availableIDs).count) 个）")
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.mutedText.color)
                    Spacer()
                    if visibleIDs.count > 1 {
                        let allPicked = visibleIDs.isSubset(of: selectedDocIDs)
                        Button(allPicked
                               ? (isFiltering ? "取消结果选择" : "清空选择")
                               : (isFiltering ? "全选结果" : "全选文档")) {
                            if allPicked {
                                selectedDocIDs.subtract(visibleIDs)
                            } else {
                                selectedDocIDs.formUnion(visibleIDs)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .workspacePointingHand()
                    }
                    Button(action: importDocuments) {
                        HStack(spacing: 4) {
                            MarginMN4Icon(.importDocument, size: 13.5, lineWidth: 1.55)
                            Text("导入本地文档…")
                                .font(MarginTokens.Typography.subbarTitle)
                        }
                        .foregroundStyle(palette.accent.color)
                    }
                    .buttonStyle(.plain)
                    .workspacePointingHand(!isCreating && !didCreate)
                    .disabled(isCreating || didCreate)
                }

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

                ScrollView {
                    LazyVStack(spacing: 0) {
                        if documents.isEmpty {
                            Text(availableIDs.isEmpty
                                 ? "当前文档库为空，可直接创建空白脑图学习集或点击右上角导入文档"
                                 : "没有匹配的文档，已选文档会保留")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                                .padding(MarginTokens.Spacing.xxl)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(documents) { document in
                                LibraryDocumentSelectionRow(
                                    document: document,
                                    isSelected: selectedDocIDs.contains(document.id),
                                    palette: palette
                                ) {
                                    if selectedDocIDs.contains(document.id) {
                                        selectedDocIDs.remove(document.id)
                                    } else {
                                        selectedDocIDs.insert(document.id)
                                        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            title = document.title
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(height: 156)
                .mn4DialogInsetSurface(palette: palette)
            }

            Button {
                openNow.toggle()
            } label: {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(
                        openNow ? .selectionCircleOn : .selectionCircleOff,
                        size: 16,
                        lineWidth: 1.55
                    )
                    .foregroundStyle(openNow ? palette.selectionCheckBlue.color : palette.mutedText.color)
                    Text("创建后立即打开学习集")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.primaryText.color)
                }
            }
            .buttonStyle(.plain)
            .workspacePointingHand()

            MN4DialogActionButtons(
                confirmTitle: "创建学习集",
                theme: theme,
                isConfirmEnabled: !isCreating && !didCreate,
                usesDefaultActionShortcut: !isNameFocused && !isSearchFocused,
                onCancel: { dismiss() },
                onConfirm: { createStudySetAndDismiss() }
            )
        }
        .mn4ModalSheetSurface(palette: palette, width: 492)
        .onChange(of: availableDocs.map(\.id)) { _, ids in
            selectedDocIDs.formIntersection(ids)
        }
        .onAppear {
            guard !hasInitialized else { return }
            hasInitialized = true
            isNameFocused = true
            selectedDocIDs = initialSelectedDocIDs.intersection(availableDocs.map(\.id))
            let presets = MN4StudySetCoverColorPreference.presets
            if !presets.isEmpty {
                let presetIndex = store.studySets.filter { !$0.isTrashed }.count % presets.count
                selectedCoverIndex = presets[presetIndex].id
            }
            if let document = availableDocs.first(where: { selectedDocIDs.contains($0.id) }) {
                title = document.title
            }
        }
    }

    private func importDocuments() {
        guard !isCreating, !didCreate else { return }
        LibraryImportExportCoordinator.presentImportPanel(store: store, revealInLibrary: false, onImported: { imported in
            guard !isCreating, !didCreate else { return }
            let importedIDs = Set(imported.map(\.id)).intersection(availableDocs.map(\.id))
            selectedDocIDs.formUnion(importedIDs)
            if !importedIDs.isEmpty { searchText = "" }
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let document = availableDocs.first(where: { importedIDs.contains($0.id) }) {
                title = document.title
            }
        })
    }

    private enum CreationError: LocalizedError {
        case folderUnavailable
        case studySetNotSaved
        case coverNotSaved

        var errorDescription: String? {
            switch self {
            case .folderUnavailable:
                return "目标文件夹已不存在，请关闭后重新选择分类"
            case .studySetNotSaved:
                return "学习集未能保存，请重试"
            case .coverNotSaved:
                return "封面设置未能保存，请重试"
            }
        }
    }

    private func createStudySetAndDismiss() {
        guard !isCreating, !didCreate else { return }
        isCreating = true
        defer { isCreating = false }
        let database = store.database
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedDocuments = availableDocs.filter { selectedDocIDs.contains($0.id) }
        let folderID = store.selectedFolderID
        let coverIndex = selectedCoverIndex

        do {
            // The store's initial record/root transaction nests here as a savepoint.
            // A failed layout, cover write or commit rolls back the entire creation.
            let created = try database.inTransaction { () throws -> StudySet in
                if let folderID, database.getFolder(id: folderID) == nil {
                    throw CreationError.folderUnavailable
                }
                let documentIDs = requestedDocuments.compactMap { document -> String? in
                    guard let current = database.getDocument(id: document.id),
                          !current.isTrashed else { return nil }
                    return current.id
                }
                let proposed = store.createStudySet(
                    title: trimmedTitle.isEmpty
                        ? "未命名学习集 \(store.studySets.filter { !$0.isTrashed }.count + 1)"
                        : trimmedTitle,
                    documentIDs: documentIDs,
                    folderID: folderID,
                    openImmediately: false
                )
                guard var created = database.getStudySet(id: proposed.id), !created.isTrashed else {
                    throw CreationError.studySetNotSaved
                }
                created.layoutStyle = layoutStyle
                created.viewMode = documentIDs.isEmpty ? .mindMapOnly : .splitDocAndMindMap
                try database.upsertStudySet(created)

                // Publish the cover cache only after the outer transaction commits.
                database.setSetting(
                    String(coverIndex),
                    forKey: MN4StudySetCoverColorPreference.keyPrefix + created.id
                )
                guard MN4StudySetCoverColorPreference.savedIndex(for: created.id, in: database) == coverIndex else {
                    throw CreationError.coverNotSaved
                }
                return created
            }

            didCreate = true
            MN4StudySetCoverPaletteCache.existing(for: database)?
                .setCachedIndex(coverIndex, for: created.id)
            store.reloadAll()
            dismiss()
            if openNow { store.openStudySet(created) }
        } catch {
            // createStudySet publishes its intermediate models; reload after rollback.
            // No pending record survives, so Retry uses the current title/documents.
            store.reloadAll()
            store.showToast("创建学习集失败：\(error.localizedDescription)")
        }
    }
}
