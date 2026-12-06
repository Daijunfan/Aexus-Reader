import SwiftUI
import MarginCore

struct NewFolderParentRequest: Identifiable {
    let id = UUID().uuidString
    let parentID: String?
}

enum QuickInfoTargetItem: Identifiable {
    case document(MarginDocument)
    case studySet(StudySet)

    var id: String {
        switch self {
        case .document(let d): return "info-doc-" + d.id
        case .studySet(let s): return "info-ss-" + s.id
        }
    }
}

enum RenameTargetItem: Identifiable {
    case document(MarginDocument)
    case studySet(StudySet)
    case folder(CategoryFolder)

    var id: String {
        switch self {
        case .document(let d): return "doc-" + d.id
        case .studySet(let s): return "ss-" + s.id
        case .folder(let f): return "fl-" + f.id
        }
    }

    var currentName: String {
        switch self {
        case .document(let d): return d.title
        case .studySet(let s): return s.title
        case .folder(let f): return f.name
        }
    }

    var headerTitle: String {
        switch self {
        case .document: return "重命名文档"
        case .studySet: return "重命名学习集"
        case .folder: return "重命名文件夹"
        }
    }
}

enum TagTargetItem: Identifiable {
    case document(MarginDocument)
    case studySet(StudySet)
    case batchDocuments(Set<String>)
    case batchStudySets(Set<String>)

    var id: String {
        switch self {
        case .document(let d): return "tag-doc-" + d.id
        case .studySet(let s): return "tag-ss-" + s.id
        case .batchDocuments(let s): return "tag-bdoc-" + s.sorted().joined(separator: ",")
        case .batchStudySets(let s): return "tag-bss-" + s.sorted().joined(separator: ",")
        }
    }
}

struct LibraryFilterPopoverView: View {
    @ObservedObject var store: MarginWorkspaceStore
    let availableTags: [(tag: String, count: Int)]
    @Binding var selectedFormat: DocumentFormat?
    @Binding var readingStatus: LibraryReadingStatusFilter
    var smartCollection: Binding<LibrarySmartCollection>? = nil
    @Environment(\.dismiss) private var dismiss

    private var palette: MarginThemePalette { store.palette }

    private var hasAnyActiveFilter: Bool {
        store.selectedTag != nil
            || selectedFormat != nil
            || readingStatus != .all
            || (smartCollection?.wrappedValue != nil && smartCollection?.wrappedValue != .all)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack {
                Text("筛选条件")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                if hasAnyActiveFilter {
                    Button("重置") {
                        store.selectedTag = nil
                        selectedFormat = nil
                        readingStatus = .all
                        smartCollection?.wrappedValue = .all
                    }
                    .buttonStyle(.plain)
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.accent.color)
                    .workspacePointingHand()
                }
            }

            if let scopeBinding = smartCollection {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    Text("书库范围")
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.mutedText.color)

                    HStack(spacing: MarginTokens.Spacing.xs) {
                        scopePill(title: "全部", target: .all, binding: scopeBinding)
                        scopePill(title: "最近", target: .recent, binding: scopeBinding)
                        scopePill(title: "收藏", target: .pinned, binding: scopeBinding)
                        scopePill(title: "未分类", target: .uncategorized, binding: scopeBinding)
                    }
                }
            }

            if store.workspaceMode == .documents {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    Text("文档格式")
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.mutedText.color)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 72), spacing: MarginTokens.Spacing.xs)],
                        spacing: MarginTokens.Spacing.xs
                    ) {
                        filterPill(title: "全部", active: selectedFormat == nil, expand: true) {
                            selectedFormat = nil
                        }
                        ForEach(DocumentFormat.allCases, id: \.self) { fmt in
                            filterPill(title: formatTitle(fmt), active: selectedFormat == fmt, expand: true) {
                                selectedFormat = (selectedFormat == fmt) ? nil : fmt
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    Text("阅读状态")
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.mutedText.color)

                    LazyVGrid(
                        columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                        spacing: MarginTokens.Spacing.xs
                    ) {
                        ForEach(LibraryReadingStatusFilter.allCases, id: \.self) { st in
                            filterPill(title: st.rawValue, active: readingStatus == st, expand: true) {
                                readingStatus = st
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                Text("标签过滤")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)

                if availableTags.isEmpty {
                    Text("暂无标签，右键项目选择「设置标签…」添加")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .padding(.vertical, MarginTokens.Spacing.xxs)
                } else {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.flexible()), GridItem(.flexible())],
                            spacing: MarginTokens.Spacing.xs
                        ) {
                            ForEach(availableTags, id: \.tag) { item in
                                let cleanItemTag = MarginWorkspaceStore.normalizeSingleTag(item.tag)
                                let active = (store.selectedTag.map(MarginWorkspaceStore.normalizeSingleTag) == cleanItemTag)
                                Button {
                                    store.selectedTag = active ? nil : cleanItemTag
                                } label: {
                                    HStack(spacing: MarginTokens.Spacing.xxs) {
                                        Text(MarginWorkspaceStore.formatHashtag(cleanItemTag))
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 2)
                                        Text("\(item.count)")
                                            .font(MarginTokens.Typography.microNumeric)
                                            .foregroundStyle(active ? palette.accent.color : palette.mutedText.color)
                                    }
                                    .font(active ? MarginTokens.Typography.sectionHeader : MarginTokens.Typography.caption)
                                    .foregroundStyle(active ? palette.accent.color : palette.primaryText.color)
                                    .padding(.horizontal, MarginTokens.Spacing.sm)
                                    .padding(.vertical, MarginTokens.Spacing.xxs)
                                    .frame(minHeight: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                            .fill(active ? palette.sidebarSelectionPill.color : palette.subtleSurface.color)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                            .strokeBorder(
                                                active ? palette.accent.withOpacity(0.32).color : palette.cardBorder.withOpacity(0.55).color,
                                                lineWidth: MarginTokens.Stroke.hairline
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .workspacePointingHand()
                                .help(MarginWorkspaceStore.formatHashtag(cleanItemTag))
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
            }
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(width: 288)
        .mn4PopoverChrome(palette: palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .presentationBackground(palette.cardElevatedBackground.color)
        .accessibilityIdentifier("mn4.library.filterPopover")
        .onExitCommand { dismiss() }
    }

    private func formatTitle(_ format: DocumentFormat) -> String {
        switch format {
        case .pdf: return "PDF"
        case .epub: return "EPUB"
        case .markdown: return "Markdown"
        case .image: return "图片"
        case .media: return "音视频"
        }
    }

    private func scopePill(
        title: String,
        target: LibrarySmartCollection,
        binding: Binding<LibrarySmartCollection>
    ) -> some View {
        let active = (binding.wrappedValue == target)
        return filterPill(title: title, active: active, expand: true) {
            binding.wrappedValue = target
            if target != .all {
                store.selectedFolderID = nil
            }
        }
    }

    private func filterPill(
        title: String,
        active: Bool,
        expand: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        LibrarySheetSelectionPill(
            title: title,
            isSelected: active,
            palette: palette,
            expands: expand,
            action: action
        )
    }
}
