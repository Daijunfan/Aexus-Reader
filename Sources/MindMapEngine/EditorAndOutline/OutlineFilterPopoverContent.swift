import SwiftUI
import AexusCore

/// The production outline filter, shared by its popover and offscreen snapshots.
@MainActor
struct OutlineFilterPopoverContent: View {
    @ObservedObject var store: AexusWorkspaceStore
    @State private var localSearchesEntireStudySet = false
    private var externalSearchesEntireStudySet: Binding<Bool>?

    init(store: AexusWorkspaceStore, searchesEntireStudySet: Binding<Bool>? = nil) {
        self.store = store
        self.externalSearchesEntireStudySet = searchesEntireStudySet
    }

    private var scope: Binding<Bool> {
        externalSearchesEntireStudySet ?? $localSearchesEntireStudySet
    }

    private var palette: AexusThemePalette { store.palette }

    private var horizontalHairline: some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(height: AexusTokens.Stroke.hairline)
    }

    var body: some View {
        let allTags: [(tag: String, count: Int)] = {
            var counts: [String: Int] = [:]
            for node in store.nodes {
                for rawTag in node.tags {
                    let tag = rawTag.hasPrefix("#") ? String(rawTag.dropFirst()) : rawTag
                    if !tag.isEmpty { counts[tag, default: 0] += 1 }
                }
            }
            return counts.map { (tag: $0.key, count: $0.value) }
                .sorted { $0.tag.localizedStandardCompare($1.tag) == .orderedAscending }
        }()

        return VStack(spacing: 0) {
            HStack {
                Text("大纲筛选")
                    .font(AexusTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Button("重置") {
                    store.filterCriteria = MindMapFilterCriteria()
                    scope.wrappedValue = false
                }
                    .buttonStyle(.plain)
                    .font(AexusTokens.Typography.cardBody)
                    .foregroundStyle(palette.accent.color)
                    .disabled(!store.filterCriteria.isActive && !scope.wrappedValue)
            }
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .frame(height: 34)
            horizontalHairline

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 0) {
                    outlineFilterSectionTitle("筛选范围")
                    outlineFilterOption(title: "焦点分支", isSelected: !scope.wrappedValue) {
                        scope.wrappedValue = false
                    }
                    .accessibilityIdentifier("study.outline.filter.focusedBranch")
                    outlineFilterOption(title: "整个学习集", isSelected: scope.wrappedValue) {
                        scope.wrappedValue = true
                    }
                    .accessibilityIdentifier("study.outline.filter.entireStudySet")

                    if !allTags.isEmpty {
                        outlineFilterSectionTitle("标签")
                        ForEach(allTags, id: \.tag) { item in
                            let selected = store.filterCriteria.tags.contains(item.tag)
                                || store.filterCriteria.tags.contains("#\(item.tag)")
                            outlineFilterOption(
                                title: "#\(item.tag)",
                                isSelected: selected,
                                count: item.count
                            ) {
                                if selected {
                                    store.filterCriteria.tags.remove(item.tag)
                                    store.filterCriteria.tags.remove("#\(item.tag)")
                                } else {
                                    store.filterCriteria.tags.insert(item.tag)
                                    store.filterCriteria.tags.insert("#\(item.tag)")
                                }
                            }
                        }
                    }

                    if !store.mountedDocuments.isEmpty {
                        outlineFilterSectionTitle("文档")
                        ForEach(store.mountedDocuments) { document in
                            let selected = store.filterCriteria.documentIDs.contains(document.id)
                            outlineFilterOption(title: document.title, isSelected: selected) {
                                if selected {
                                    store.filterCriteria.documentIDs.remove(document.id)
                                } else {
                                    store.filterCriteria.documentIDs.insert(document.id)
                                }
                            }
                        }
                    }

                    outlineFilterSectionTitle("颜色")
                    ForEach(AexusTokens.highlightPalette) { swatch in
                        let selected = store.filterCriteria.colorIndices.contains(swatch.index)
                        Button {
                            if selected {
                                store.filterCriteria.colorIndices.remove(swatch.index)
                            } else {
                                store.filterCriteria.colorIndices.insert(swatch.index)
                            }
                        } label: {
                            HStack(spacing: AexusTokens.Spacing.sm) {
                                ReaderIcon(selected ? .selectionCircleOn : .selectionCircleOff, size: 15)
                                    .foregroundStyle(selected ? palette.accent.color : palette.mutedText.color)
                                ReaderSwatchDot(colorIndex: swatch.index, size: 13, isSelected: false, onDarkSurface: palette.isDark)
                                Text(swatch.name)
                                    .font(AexusTokens.Typography.cardBody)
                                    .foregroundStyle(palette.primaryText.color)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, AexusTokens.Spacing.lg)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(swatch.name)
                        .accessibilityValue(selected ? "已选" : "未选")
                    }

                    outlineFilterSectionTitle("内容")
                    outlineFilterOption(title: "含有批注", isSelected: store.filterCriteria.onlyWithComments) {
                        store.filterCriteria.onlyWithComments.toggle()
                    }
                    outlineFilterOption(title: "含有挖空", isSelected: store.filterCriteria.onlyWithCloze) {
                        store.filterCriteria.onlyWithCloze.toggle()
                    }
                }
                .padding(.bottom, AexusTokens.Spacing.xs)
            }
            .frame(maxHeight: 420)
        }
        .frame(width: 268)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func outlineFilterSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(AexusTokens.Typography.subbarTitle)
            .foregroundStyle(palette.secondaryText.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .frame(height: 27)
            .background(palette.toolbarBackground.color)
    }

    private func outlineFilterOption(
        title: String,
        isSelected: Bool,
        count: Int? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(isSelected ? .selectionCircleOn : .selectionCircleOff, size: 15)
                    .foregroundStyle(isSelected ? palette.accent.color : palette.mutedText.color)
                Text(title)
                    .font(AexusTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let count {
                    Text("\(count)")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                }
            }
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .padding(.vertical, AexusTokens.Spacing.xxs)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "已选" : "未选")
    }
}
