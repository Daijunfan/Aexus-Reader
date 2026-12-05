import SwiftUI
import MarginCore

enum MoveToFolderTargetItem: Identifiable {
    case documents(Set<String>)
    case studySets(Set<String>)
    case folder(CategoryFolder)

    var id: String {
        switch self {
        case .documents(let ids): return "move-docs-" + ids.sorted().joined(separator: ",")
        case .studySets(let ids): return "move-sets-" + ids.sorted().joined(separator: ",")
        case .folder(let folder): return "move-folder-" + folder.id
        }
    }

    var title: String {
        switch self {
        case .documents(let ids): return "移动 \(ids.count) 份文档至文件夹"
        case .studySets(let ids): return "移动 \(ids.count) 个学习集至文件夹"
        case .folder(let folder): return "移动文件夹「\(folder.name)」"
        }
    }
}

struct LibraryMoveToFolderSheet: View {
    @ObservedObject var store: MarginWorkspaceStore
    let target: MoveToFolderTargetItem
    @Environment(\.dismiss) private var dismiss
    @State private var selectedFolderID: String? = nil
    // nil is a real destination, so opening the sheet must not implicitly select it.
    @State private var hasChosenDestination = false
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool

    private struct FolderChoice: Identifiable {
        let folder: CategoryFolder
        let depth: Int
        let path: String
        var id: String { folder.id }
    }

    private var palette: MarginThemePalette { store.palette }
    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var rootChoiceTitle: String {
        if case .folder = target { return "根目录" }
        return "根目录"
    }

    private var showsRootChoice: Bool {
        searchQuery.isEmpty || rootChoiceTitle.localizedStandardContains(searchQuery)
    }

    /// Use current published models, not the target captured before the sheet opened.
    /// A missing or trashed source requires the caller to select the items again.
    private var sourceLocations: Set<String?>? {
        switch target {
        case .documents(let ids):
            let items = store.documents.filter { ids.contains($0.id) && !$0.isTrashed }
            guard !ids.isEmpty, items.count == ids.count else { return nil }
            return Set(items.map(\.folderID))
        case .studySets(let ids):
            let items = store.studySets.filter { ids.contains($0.id) && !$0.isTrashed }
            guard !ids.isEmpty, items.count == ids.count else { return nil }
            return Set(items.map(\.folderID))
        case .folder(let moving):
            guard let current = store.folders.first(where: { $0.id == moving.id }) else { return nil }
            return [current.parentID]
        }
    }

    private var folderHierarchy: [FolderChoice] {
        let childrenByParent = Dictionary(grouping: store.folders, by: \.parentID)
            .mapValues { children in
                children.sorted { lhs, rhs in
                    if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                    let order = lhs.name.localizedStandardCompare(rhs.name)
                    return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
                }
            }
        var excluded = Set<String>()
        if case .folder(let moving) = target {
            var descendants = [moving.id]
            while let id = descendants.popLast() {
                guard excluded.insert(id).inserted else { continue }
                descendants.append(contentsOf: (childrenByParent[id] ?? []).map(\.id))
            }
        }

        var result: [FolderChoice] = []
        var visited = Set<String>()
        var pending = (childrenByParent[nil] ?? []).reversed().map {
            FolderChoice(folder: $0, depth: 0, path: $0.name)
        }
        while let item = pending.popLast() {
            let folder = item.folder
            guard !excluded.contains(folder.id), visited.insert(folder.id).inserted else {
                continue
            }
            result.append(item)
            for child in (childrenByParent[folder.id] ?? []).reversed() {
                pending.append(FolderChoice(
                    folder: child, depth: item.depth + 1, path: item.path + " / " + child.name
                ))
            }
        }
        return result
    }

    private func filteredFolders(in hierarchy: [FolderChoice]) -> [FolderChoice] {
        guard !searchQuery.isEmpty else { return hierarchy }
        var matchingIDs = Set(hierarchy.filter {
            $0.path.localizedStandardContains(searchQuery)
        }.map(\.id))
        // Retain ancestor rows so identically named matches remain distinguishable.
        for item in hierarchy.reversed() where matchingIDs.contains(item.id) {
            if let parentID = item.folder.parentID { matchingIDs.insert(parentID) }
        }
        return hierarchy.filter { matchingIDs.contains($0.id) }
    }

    private var canConfirmMove: Bool {
        guard hasChosenDestination, let locations = sourceLocations,
              locations.contains(where: { $0 != selectedFolderID }) else { return false }
        if let selectedFolderID {
            // Search only filters the list; the chosen destination remains visible in the summary.
            // The rooted hierarchy excludes self, descendants and invalid parent chains.
            return folderHierarchy.contains { $0.id == selectedFolderID }
        }
        return true
    }

    private var selectionSummary: String {
        guard sourceLocations != nil else { return "所选项目已变化，请关闭后重新选择。" }
        guard hasChosenDestination else { return "请选择目标文件夹" }
        if let selectedFolderID {
            guard let choice = folderHierarchy.first(where: { $0.id == selectedFolderID }) else {
                return "目标文件夹已不可用，请重新选择"
            }
            return "目标：\(choice.path)"
        }
        return "目标：\(rootChoiceTitle)"
    }

    var body: some View {
        let theme = MN4LibraryTheme(palette: palette)
        let visibleFolders = filteredFolders(in: folderHierarchy)
        let locations = sourceLocations
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryFolder, size: 18, lineWidth: 1.60)
                    .foregroundStyle(palette.secondaryText.color)
                Text(target.title)
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                MarginMN4Icon(.search, size: 14, lineWidth: 1.55)
                    .foregroundStyle(isSearchFocused ? palette.accent.color : palette.mutedText.color)
                TextField("搜索目标文件夹", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .onSubmit {}
            }
            .mn4DialogFieldSurface(palette: palette, isFocused: isSearchFocused)

            ScrollView {
                LazyVStack(spacing: 0) {
                    if showsRootChoice {
                        folderChoiceRow(
                            title: rootChoiceTitle, path: rootChoiceTitle, depth: 0,
                            folderID: nil, sourceLocations: locations
                        )
                    }
                    ForEach(visibleFolders) { item in
                        folderChoiceRow(
                            title: item.folder.name, path: item.path,
                            depth: item.depth + (showsRootChoice ? 1 : 0),
                            folderID: item.id, sourceLocations: locations
                        )
                    }
                    if visibleFolders.isEmpty && !showsRootChoice {
                        Text("没有匹配的目标文件夹")
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.mutedText.color)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, MarginTokens.Spacing.xl)
                    }
                }
            }
            .frame(height: 196)
            .mn4DialogInsetSurface(palette: palette)

            Text(selectionSummary)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(selectionSummary)

            MN4DialogActionButtons(
                confirmTitle: "移动到此处",
                theme: theme,
                isConfirmEnabled: canConfirmMove,
                usesDefaultActionShortcut: !isSearchFocused,
                onCancel: { dismiss() },
                onConfirm: commitMove
            )
        }
        .mn4ModalSheetSurface(palette: palette, width: 392)
        .onChange(of: store.folders) { _, _ in invalidateUnavailableSelection() }
        .onChange(of: sourceLocations) { _, _ in invalidateUnavailableSelection() }
        .onChange(of: target.id) { _, _ in
            hasChosenDestination = false
            selectedFolderID = nil
        }
    }

    private func folderChoiceRow(
        title: String,
        path: String,
        depth: Int,
        folderID: String?,
        sourceLocations: Set<String?>?
    ) -> some View {
        let isSelected = hasChosenDestination && selectedFolderID == folderID
        let isCurrentLocation = sourceLocations?.count == 1 && sourceLocations?.contains(folderID) == true
        let isEnabled = sourceLocations != nil && !isCurrentLocation
        return Button {
            selectedFolderID = folderID
            hasChosenDestination = true
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                if depth > 0 {
                    Spacer().frame(width: CGFloat(min(depth, 6)) * 14)
                }
                MarginMN4Icon(.libraryFolder, size: 15, lineWidth: 1.55)
                    .foregroundStyle(isSelected ? palette.onAccentForeground.color : palette.secondaryText.color)
                Text(title)
                    .font(isSelected ? MarginTokens.Typography.sidebarRow(selected: true) : MarginTokens.Typography.cardBody)
                    .foregroundStyle(isSelected ? palette.onAccentForeground.color : palette.primaryText.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isCurrentLocation {
                    Text("当前位置")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                } else if isSelected {
                    MarginMN4Icon(.checkmark, size: 13.5, lineWidth: 1.60)
                        .foregroundStyle(palette.onAccentForeground.color)
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: 32)
            .background(isSelected ? palette.accent.color : Color.clear)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.divider.withOpacity(0.50).color)
                    .frame(height: MarginTokens.Stroke.hairline)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .workspacePointingHand(isEnabled)
        .disabled(!isEnabled)
        .help(path)
        .accessibilityLabel(path)
        .accessibilityValue(isCurrentLocation ? "当前位置" : (isSelected ? "已选择" : "未选择"))
    }

    private func invalidateUnavailableSelection() {
        guard hasChosenDestination, !canConfirmMove else { return }
        hasChosenDestination = false
        selectedFolderID = nil
    }

    private func commitMove() {
        guard canConfirmMove else { return }
        let destinationID = selectedFolderID
        let didMove: Bool
        switch target {
        case .documents(let ids):
            let changedIDs = Set(store.documents.filter {
                ids.contains($0.id) && !$0.isTrashed && $0.folderID != destinationID
            }.map(\.id))
            guard !changedIDs.isEmpty else { return }
            store.libraryMoveDocuments(ids: changedIDs, toFolderID: destinationID)
            let movedIDs = Set(store.documents.lazy.filter {
                changedIDs.contains($0.id) && $0.folderID == destinationID
            }.map(\.id))
            didMove = changedIDs.isSubset(of: movedIDs)
        case .studySets(let ids):
            let changedIDs = Set(store.studySets.filter {
                ids.contains($0.id) && !$0.isTrashed && $0.folderID != destinationID
            }.map(\.id))
            guard !changedIDs.isEmpty else { return }
            store.libraryMoveStudySets(ids: changedIDs, toFolderID: destinationID)
            let movedIDs = Set(store.studySets.lazy.filter {
                changedIDs.contains($0.id) && $0.folderID == destinationID
            }.map(\.id))
            didMove = changedIDs.isSubset(of: movedIDs)
        case .folder(let folder):
            store.libraryMoveFolder(id: folder.id, newParentID: destinationID)
            if let movedFolder = store.folders.first(where: { $0.id == folder.id }) {
                didMove = movedFolder.parentID == destinationID
            } else {
                didMove = false
            }
        }
        // These helpers refresh published records synchronously after a successful mutation.
        // Keep the destination visible if a database failure prevented the requested move.
        if didMove { dismiss() }
    }
}
