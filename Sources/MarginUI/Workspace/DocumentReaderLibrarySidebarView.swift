import SwiftUI
import MarginCore

/// The document library remains available beside the reader without replacing
/// the document-local contents, thumbnails, bookmarks, and excerpts drawer.
@MainActor
struct DocumentReaderLibrarySidebarView: View {
    @ObservedObject var store: MarginWorkspaceStore
    let isImporting: Bool
    let onImport: () -> Void
    let onClose: () -> Void

    @State private var searchQuery = ""
    @State private var scope: DocumentScope = .all
    @State private var selectedFolderID: String?
    @State private var hoveredDocumentID: String?
    @State private var directDeleteDocument: MarginDocument?

    private enum DocumentScope: Hashable {
        case all
        case opened
    }

    private struct FolderChoice: Identifiable {
        let id: String
        let title: String
    }

    private struct DocumentSnapshot {
        let documents: [MarginDocument]
        let openIDs: Set<String>
        let totalCount: Int
        let openCount: Int
    }

    init(
        store: MarginWorkspaceStore,
        isImporting: Bool,
        onImport: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.isImporting = isImporting
        self.onImport = onImport
        self.onClose = onClose
    }

    private var palette: MarginThemePalette { store.palette }

    var body: some View {
        let snapshot = documentSnapshot

        VStack(spacing: 0) {
            header
            WorkspaceHairline(.horizontal, palette: palette)

            VStack(spacing: 9) {
                searchField
                HStack(spacing: 2) {
                    ForEach([DocumentScope.all, DocumentScope.opened], id: \.self) { candidate in
                        let isSelected = scope == candidate
                        let title = candidate == .all ? "全部 \(snapshot.totalCount)" : "已打开 \(snapshot.openCount)"
                        Button {
                            scope = candidate
                        } label: {
                            Text(title)
                                .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                                .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
                                .frame(maxWidth: .infinity, minHeight: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                        .fill(isSelected ? palette.segmentedActiveThumb.color : Color.clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .workspacePointingHand()
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                        .fill(palette.segmentedTrack.color)
                )
                .accessibilityIdentifier("document.librarySidebar.scope")

                if !store.folders.isEmpty {
                    folderPicker
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            WorkspaceHairline(.horizontal, palette: palette)

            if snapshot.documents.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 2) {
                        ForEach(snapshot.documents) { document in
                            documentRow(
                                document,
                                isOpen: snapshot.openIDs.contains(document.id)
                            )
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("document.librarySidebar.list")
            }

            WorkspaceHairline(.horizontal, palette: palette)
            footer(visibleCount: snapshot.documents.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.sidebarBackground.color)
        .onChange(of: store.folders) { _, folders in
            if let selectedFolderID, !folders.contains(where: { $0.id == selectedFolderID }) {
                self.selectedFolderID = nil
            }
        }
        .sheet(item: $directDeleteDocument) { doc in
            LibraryDirectDeleteConfirmationSheet(
                store: store,
                target: .documents(ids: [doc.id], titles: [doc.title]),
                onDismiss: { directDeleteDocument = nil }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("文档资料库侧栏")
        .accessibilityIdentifier("document.librarySidebar")
    }

    private var header: some View {
        HStack(spacing: 8) {
            MarginMN4Icon(.libraryDocuments, size: 17)
                .foregroundStyle(palette.secondaryText.color)
            Text("文档")
                .font(MarginTokens.Typography.toolbarItem(selected: true))
                .foregroundStyle(palette.primaryText.color)
            Spacer(minLength: 8)
            Button(action: onClose) {
                MarginMN4Icon(.closeCross, size: 12)
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
            .help("收起文档资料库")
            .accessibilityLabel("收起文档资料库")
            .accessibilityIdentifier("document.librarySidebar.close")
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: 38)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            MarginMN4Icon(.search, size: 13)
                .foregroundStyle(palette.mutedText.color)
            TextField("搜索文档名称", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(palette.primaryText.color)
                .onSubmit {
                    if let document = documentSnapshot.documents.first {
                        open(document)
                    }
                }
                .onExitCommand {
                    if searchQuery.isEmpty {
                        onClose()
                    } else {
                        searchQuery = ""
                    }
                }
                .accessibilityIdentifier("document.librarySidebar.search")
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    MarginMN4Icon(.closeCross, size: 10)
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 18, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
                .help("清除搜索")
                .accessibilityLabel("清除文档搜索")
                .accessibilityIdentifier("document.librarySidebar.clearSearch")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(palette.subtleSurface.color)
        )
    }

    private var folderPicker: some View {
        HStack(spacing: 6) {
            MarginMN4Icon(.libraryFolder, size: 14)
                .foregroundStyle(palette.secondaryText.color)
            MN4CustomPopoverPicker(
                selection: $selectedFolderID,
                options: [MN4PopoverPickerOption<String?>(value: nil, title: "全部文件夹", iconKind: .libraryFolder)]
                    + folderChoices.map { MN4PopoverPickerOption<String?>(value: $0.id, title: $0.title, iconKind: .libraryFolder) },
                palette: palette,
                arrowEdge: .bottom,
                minWidth: 184,
                buttonHeight: 24
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("按文件夹及其子文件夹筛选")
            .accessibilityLabel("文档文件夹")
            .accessibilityIdentifier("document.librarySidebar.folder")
        }
    }

    private func documentRow(_ document: MarginDocument, isOpen: Bool) -> some View {
        let isActive = store.activeDocument?.id == document.id
        let isHovered = hoveredDocumentID == document.id

        return HStack(spacing: 4) {
            Button {
                open(document)
            } label: {
                HStack(spacing: 9) {
                    MarginMN4Icon(
                        document.format == .image ? .imagePhoto : .libraryDocuments,
                        size: 23
                    )
                    .foregroundStyle(isActive ? palette.accent.color : palette.secondaryText.color)
                    .frame(width: 29, height: 38)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(document.title)
                            .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(palette.primaryText.color)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 5) {
                            Text(document.sourceFormatDisplayName)
                            if document.pageCount > 0 {
                                Text("· \(document.pageCount) \(document.format == .epub ? "章" : "页")")
                            }
                            if isOpen {
                                Text("· 已打开")
                            }
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(palette.secondaryText.color)
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isActive {
                        MarginMN4Icon(.checkmark, size: 12)
                            .foregroundStyle(palette.accent.color)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()

            MN4CustomPopoverButton(
                palette: palette,
                arrowEdge: .trailing,
                minWidth: 184,
                maxWidth: 240,
                controlID: "document.librarySidebar.more.\(document.id)",
                controlLabel: "文档更多操作",
                sections: {
                    var primaryItems: [MN4PopoverMenuItem] = [
                        MN4PopoverMenuItem(id: "sidebar.open.\(document.id)", title: "打开文档", iconKind: .libraryDocuments) {
                            open(document)
                        }
                    ]
                    if isOpen {
                        primaryItems.append(
                            MN4PopoverMenuItem(id: "sidebar.close.\(document.id)", title: "关闭标签页", iconKind: .closeCross) {
                                store.closeReaderDocument(document.id)
                            }
                        )
                    }
                    let destructiveItems: [MN4PopoverMenuItem] = [
                        MN4PopoverMenuItem(
                            id: "sidebar.trash.\(document.id)",
                            title: "移入回收站",
                            iconKind: .libraryTrash,
                            isDestructive: true
                        ) {
                            store.libraryMoveDocumentsToTrash(ids: [document.id], isTrashed: true)
                        },
                        MN4PopoverMenuItem(
                            id: "sidebar.directDelete.\(document.id)",
                            title: "直接删除…",
                            systemImage: "trash.slash",
                            isDestructive: true,
                            accessibilityIdentifier: "document.librarySidebar.directDelete.\(document.id)"
                        ) {
                            directDeleteDocument = document
                        }
                    ]
                    return [
                        MN4PopoverMenuSection(id: "primary", items: primaryItems),
                        MN4PopoverMenuSection(id: "destructive", items: destructiveItems)
                    ]
                }
            ) {
                MarginMN4Icon(.ellipsis, size: 13.5)
                    .foregroundStyle(isHovered || isActive ? palette.primaryText.color : palette.mutedText.color.opacity(0.65))
                    .frame(width: 24, height: 24)
            }
            .accessibilityLabel("文档更多操作")
            .accessibilityIdentifier("document.librarySidebar.more.\(document.id)")
            .help("文档操作")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(
                    isActive ? palette.sidebarSelectionPill.color
                        : (isHovered ? palette.hoverFill.color : Color.clear)
                )
        )
        .onHover { isHovering in
            if isHovering {
                hoveredDocumentID = document.id
            } else if hoveredDocumentID == document.id {
                hoveredDocumentID = nil
            }
        }
        .contextMenu {
            Button("打开文档") { open(document) }
            if isOpen {
                Divider()
                Button("关闭标签页") {
                    store.closeReaderDocument(document.id)
                }
                .accessibilityIdentifier("document.librarySidebar.closeTab.\(document.id)")
            }
            Divider()
            Button(role: .destructive) {
                store.libraryMoveDocumentsToTrash(ids: [document.id], isTrashed: true)
            } label: {
                Label { Text("移入回收站") } icon: { MarginMN4Icon(.libraryTrash) }
            }
            Button(role: .destructive) {
                directDeleteDocument = document
            } label: {
                Label { Text("直接删除…") } icon: { Image(systemName: "trash.slash") }
            }
            .accessibilityIdentifier("document.librarySidebar.directDelete.\(document.id)")
        }
        .help(document.title)
        .accessibilityLabel(document.title)
        .accessibilityValue(isActive ? "当前阅读" : (isOpen ? "已打开" : ""))
        .accessibilityIdentifier("document.librarySidebar.document.\(document.id)")
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            MarginMN4Icon(.libraryDocuments, size: 30)
                .foregroundStyle(palette.mutedText.color)
            Text(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                 ? "此范围内暂无文档" : "没有匹配的文档")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.secondaryText.color)
            if !searchQuery.isEmpty || selectedFolderID != nil || scope == .opened {
                Button("显示全部文档") {
                    searchQuery = ""
                    selectedFolderID = nil
                    scope = .all
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
                .font(.system(size: 11))
                .foregroundStyle(palette.accent.color)
                .accessibilityIdentifier("document.librarySidebar.resetFilters")
            }
        }
        .padding(16)
        .accessibilityIdentifier("document.librarySidebar.empty")
    }

    private func footer(visibleCount: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(visibleCount) 个文档")
                .font(.system(size: 10.5))
                .foregroundStyle(palette.secondaryText.color)
                .accessibilityIdentifier("document.librarySidebar.count")
            Spacer(minLength: 8)
            Button {
                guard !isImporting else { return }
                onImport()
            } label: {
                HStack(spacing: 5) {
                    if isImporting {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 13, height: 13)
                    } else {
                        MarginMN4Icon(.importDocument, size: 13)
                    }
                    Text(isImporting ? "正在导入…" : "导入…")
                        .font(.system(size: 11))
                }
                .foregroundStyle(palette.accent.color)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand(!isImporting)
            .disabled(isImporting)
            .help("导入文档")
            .accessibilityLabel(isImporting ? "正在导入文档" : "导入文档")
            .accessibilityIdentifier("document.librarySidebar.import")
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    private func open(_ document: MarginDocument) {
        guard store.activeDocument?.id != document.id else { return }
        store.openDocument(document)
    }

    /// Filtering and membership are resolved once for each body update, never
    /// per row. The opened scope keeps the same order as the document tab strip.
    private var documentSnapshot: DocumentSnapshot {
        let allDocuments = store.documents.filter { !$0.isTrashed }
        let openedDocuments = store.openReaderDocuments.filter { !$0.isTrashed }
        let openIDs = Set(openedDocuments.map(\.id))
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderIDs = selectedFolderIDs
        let source = scope == .opened ? openedDocuments : allDocuments
        let filtered = source.filter { document in
            if let folderIDs {
                guard let folderID = document.folderID, folderIDs.contains(folderID) else { return false }
            }
            return query.isEmpty || document.title.localizedStandardContains(query)
        }
        return DocumentSnapshot(
            documents: filtered,
            openIDs: openIDs,
            totalCount: allDocuments.count,
            openCount: openedDocuments.count
        )
    }

    private var selectedFolderIDs: Set<String>? {
        guard let selectedFolderID else { return nil }
        let children = Dictionary(grouping: store.folders, by: \.parentID)
        var included: Set<String> = [selectedFolderID]
        var pending = [selectedFolderID]
        while let parentID = pending.popLast() {
            for child in children[Optional(parentID)] ?? [] {
                if included.insert(child.id).inserted {
                    pending.append(child.id)
                }
            }
        }
        return included
    }

    private var folderChoices: [FolderChoice] {
        let foldersByID = Dictionary(
            store.folders.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return store.folders.map { folder in
            var names = [folder.name]
            var parentID = folder.parentID
            var visited: Set<String> = [folder.id]
            while let id = parentID, visited.insert(id).inserted,
                  let parent = foldersByID[id] {
                names.append(parent.name)
                parentID = parent.parentID
            }
            return FolderChoice(id: folder.id, title: names.reversed().joined(separator: " / "))
        }
        .sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
