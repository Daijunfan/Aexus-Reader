import Foundation
import SwiftUI
import MarginCore

extension ReviewStudioView {
    /// Rating filters use the latest recorded result, never an arbitrary log row.
    var latestReviewRatingsByCard: [String: ReviewRating] {
        var latest: [String: ReviewLog] = [:]
        for log in store.allReviewLogs {
            if let previous = latest[log.cardID] {
                guard log.reviewedAt > previous.reviewedAt
                    || (log.reviewedAt == previous.reviewedAt && log.id > previous.id) else { continue }
            }
            latest[log.cardID] = log
        }
        return latest.mapValues(\.rating)
    }

    var activeReviewFilterCount: Int {
        [
            filterDueOnly, selectedRatingFilter != nil, filterStarredOnly,
            selectedTagFilter != nil, selectedDocumentFilter != nil,
            selectedColorFilter != nil, selectedModeFilter != nil
        ].filter { $0 }.count
    }

    var hasActiveReviewFilters: Bool {
        activeReviewFilterCount > 0 || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var reviewFilterTags: [String] {
        Set(allScopedCards.flatMap(\.tags)).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    private var reviewFilterDocuments: [MarginDocument] {
        let ids = Set(allScopedCards.compactMap(\.documentID))
        return store.documents.filter { ids.contains($0.id) && !$0.isTrashed }.sorted {
            let comparison = $0.title.localizedStandardCompare($1.title)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    var reviewFilterMenu: some View {
        Button {
            isReviewFilterPopoverPresented.toggle()
        } label: {
            HStack(spacing: 3) {
                MarginMN4Icon(.filterFunnel, size: 16)
                if activeReviewFilterCount > 0 {
                    Text("\(activeReviewFilterCount)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                }
            }
            .foregroundStyle(
                activeReviewFilterCount > 0
                    ? brandTint
                    : (isCharcoalSessionToolbar ? reviewStageForeground : palette.secondaryText.color)
            )
            .padding(.horizontal, activeReviewFilterCount > 0 ? MarginTokens.Spacing.xs : 0)
            .frame(minWidth: 28, minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: isCharcoalSessionToolbar
                ? .stageGhost(foreground: reviewStageForeground, isActive: isReviewFilterPopoverPresented || activeReviewFilterCount > 0)
                : .ghost(palette: palette, isActive: isReviewFilterPopoverPresented || activeReviewFilterCount > 0),
            cornerRadius: MarginTokens.Radius.control,
            pressedScale: 0.94
        ))
        .help("筛选复习卡片；多个条件同时生效")
        .accessibilityLabel("筛选复习卡片")
        .accessibilityValue(activeReviewFilterCount == 0 ? "未筛选" : "\(activeReviewFilterCount) 项条件")
        .accessibilityIdentifier("review.filter")
        .mn4LiveTestableControl(id: "review.toolbar.filter", label: "筛选复习卡片") {
            isReviewFilterPopoverPresented.toggle()
        }
        .popover(isPresented: $isReviewFilterPopoverPresented) {
            reviewFilterPopover
                .presentationBackground(palette.cardElevatedBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    /// The live filter popover and headless snapshot render this exact content.
    var reviewFilterPopover: some View {
        VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("筛选")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)
                Button {
                    isReviewFilterPopoverPresented = false
                } label: {
                    MarginMN4Icon(.closeCross, size: 12, lineWidth: 1.38)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                .accessibilityLabel("关闭复习筛选")
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .padding(.vertical, MarginTokens.Spacing.sm)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    reviewFilterSectionHeader("到期")
                    reviewFilterOptionRow(
                        "到期", isSelected: filterDueOnly,
                        accessibilityID: "review.filter.due"
                    ) {
                        filterDueOnly.toggle()
                        syncCurrentCardSelection()
                    }

                    reviewFilterSectionHeader("评分")
                    ForEach(ReviewRating.allCases, id: \.self) { rating in
                        reviewFilterOptionRow(
                            reviewFilterRatingTitle(rating),
                            isSelected: selectedRatingFilter == rating,
                            accessibilityID: "review.filter.rating.\(rating)"
                        ) {
                            selectedRatingFilter = selectedRatingFilter == rating ? nil : rating
                            syncCurrentCardSelection()
                        }
                    }

                    reviewFilterSectionHeader("收藏")
                    reviewFilterOptionRow(
                        "星标", isSelected: filterStarredOnly,
                        accessibilityID: "review.filter.starred"
                    ) {
                        filterStarredOnly.toggle()
                        syncCurrentCardSelection()
                    }

                    reviewFilterSectionHeader("标签")
                    if reviewFilterTags.isEmpty {
                        reviewFilterEmptyLabel("当前范围没有标签")
                    } else {
                        ForEach(reviewFilterTags, id: \.self) { tag in
                            reviewFilterOptionRow(
                                tag.hasPrefix("#") ? tag : "#\(tag)",
                                isSelected: selectedTagFilter == tag,
                                accessibilityID: "review.filter.tag.\(tag)"
                            ) {
                                selectedTagFilter = selectedTagFilter == tag ? nil : tag
                                syncCurrentCardSelection()
                            }
                        }
                    }

                    reviewFilterSectionHeader("文档")
                    if reviewFilterDocuments.isEmpty {
                        reviewFilterEmptyLabel("当前范围没有来源文档")
                    } else {
                        ForEach(reviewFilterDocuments) { document in
                            reviewFilterOptionRow(
                                document.title,
                                isSelected: selectedDocumentFilter == document.id,
                                accessibilityID: "review.filter.document.\(document.id)"
                            ) {
                                selectedDocumentFilter = selectedDocumentFilter == document.id ? nil : document.id
                                syncCurrentCardSelection()
                            }
                        }
                    }

                    reviewFilterSectionHeader("颜色")
                    ForEach(0..<16, id: \.self) { colorIndex in
                        reviewFilterColorRow(colorIndex)
                    }

                    reviewFilterSectionHeader("题型")
                    ForEach(FlashcardQuestionMode.allCases, id: \.self) { mode in
                        reviewFilterOptionRow(
                            mode.displayTitle,
                            isSelected: selectedModeFilter == mode,
                            accessibilityID: "review.filter.mode.\(mode)"
                        ) {
                            selectedModeFilter = selectedModeFilter == mode ? nil : mode
                            syncCurrentCardSelection()
                        }
                    }
                }
                .padding(.bottom, MarginTokens.Spacing.sm)
            }
            .frame(height: 380)
            .accessibilityIdentifier("review.filter.options")

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            HStack(spacing: MarginTokens.Spacing.sm) {
                Button {
                    resetReviewFilters()
                } label: {
                    Text("清除筛选与搜索")
                        .foregroundStyle(hasActiveReviewFilters ? brandTint : palette.mutedText.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 3)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.97))
                .disabled(!hasActiveReviewFilters)
                .accessibilityIdentifier("review.filter.clear")
                Spacer(minLength: 0)
                Text("\(filteredCards.count) 张")
                    .foregroundStyle(palette.mutedText.color)
                    .monospacedDigit()
                    .accessibilityLabel("符合筛选的卡片共 \(filteredCards.count) 张")
            }
            .font(MarginTokens.Typography.caption)
            .padding(MarginTokens.Spacing.md)
        }
        .frame(width: 260)
        .background(palette.cardElevatedBackground.color)
        .accessibilityIdentifier("review.filter.popover")
        .onExitCommand { isReviewFilterPopoverPresented = false }
    }

    private func reviewFilterSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(MarginTokens.Typography.sectionHeader)
            .foregroundStyle(palette.primaryText.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MarginTokens.Spacing.md)
            .padding(.vertical, MarginTokens.Spacing.xs)
            .background(palette.subtleSurface.color)
            .accessibilityAddTraits(.isHeader)
    }

    private func reviewFilterEmptyLabel(_ title: String) -> some View {
        Text(title)
            .font(MarginTokens.Typography.caption)
            .foregroundStyle(palette.mutedText.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MarginTokens.Spacing.md)
            .padding(.vertical, MarginTokens.Spacing.sm)
    }

    private func reviewFilterOptionRow(
        _ title: String,
        isSelected: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.md) {
                MarginMN4Icon(
                    isSelected ? .selectionCircleOn : .selectionCircleOff,
                    size: 16,
                    lineWidth: 1.38
                )
                .foregroundStyle(isSelected ? brandTint : palette.mutedText.color)
                .accessibilityHidden(true)
                Text(title)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .padding(.vertical, MarginTokens.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .row(palette: palette, isSelected: isSelected), cornerRadius: 0, pressedScale: 0.995))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "已选择" : "未选择")
        .accessibilityHint("切换此筛选条件")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID)
    }

    private func reviewFilterColorRow(_ colorIndex: Int) -> some View {
        let isSelected = selectedColorFilter == colorIndex
        return Button {
            selectedColorFilter = isSelected ? nil : colorIndex
            syncCurrentCardSelection()
        } label: {
            HStack(spacing: MarginTokens.Spacing.md) {
                MarginMN4Icon(
                    isSelected ? .selectionCircleOn : .selectionCircleOff,
                    size: 16,
                    lineWidth: 1.38
                )
                .foregroundStyle(isSelected ? brandTint : palette.mutedText.color)
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(MarginTokens.swatch(colorIndex).cardHeader.color)
                    .frame(height: 20)
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .stroke(
                                isSelected ? brandTint : palette.divider.color,
                                lineWidth: isSelected ? 1.5 : MarginTokens.Stroke.hairline
                            )
                    )
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .padding(.vertical, MarginTokens.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .row(palette: palette, isSelected: isSelected), cornerRadius: 0, pressedScale: 0.995))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("颜色 \(colorIndex + 1)")
        .accessibilityValue(isSelected ? "已选择" : "未选择")
        .accessibilityHint("切换此颜色筛选")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("review.filter.color.\(colorIndex)")
    }

    var reviewSortMenu: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 184,
            controlID: "review.toolbar.sort",
            controlLabel: "卡片排序",
            sections: {
                var sections = [
                    MN4PopoverMenuSection(
                        id: "sort",
                        title: "排序方式",
                        items: ReviewQueueSortOrder.allCases.map { order in
                            MN4PopoverMenuItem(
                                id: order.rawValue,
                                title: order.title,
                                isSelected: sortOrder == order
                            ) {
                                setReviewSortOrder(order)
                            }
                        }
                    )
                ]
                if sortOrder == .randomShuffle {
                    sections.append(MN4PopoverMenuSection(id: "reshuffle", items: [
                        MN4PopoverMenuItem(id: "reshuffle-now", title: "重新随机排序", iconKind: .refresh) {
                            setReviewSortOrder(.randomShuffle)
                        }
                    ]))
                }
                return sections
            }
        ) {
            MarginMN4Icon(.sortArrows, size: 16)
                .foregroundStyle(isCharcoalSessionToolbar ? reviewStageForeground : palette.secondaryText.color)
                .frame(width: 28, height: 26)
        }
        .help("卡片排序：\(sortOrder.title)")
        .accessibilityLabel("排序复习卡片")
        .accessibilityValue(sortOrder.title)
        .accessibilityIdentifier("review.sort")
    }

    func resetReviewFilters() {
        filterDueOnly = false
        selectedRatingFilter = nil
        filterStarredOnly = false
        selectedTagFilter = nil
        selectedDocumentFilter = nil
        selectedColorFilter = nil
        selectedModeFilter = nil
        searchQuery = ""
        syncCurrentCardSelection()
    }

    func setReviewSortOrder(_ order: ReviewQueueSortOrder) {
        if order == .randomShuffle { shuffleSeed &+= 1 }
        sortOrder = order
        syncCurrentCardSelection()
    }

    private func reviewChoiceBinding<Value: Equatable>(
        _ selection: Binding<Value?>, value: Value?
    ) -> Binding<Bool> {
        Binding(
            get: { selection.wrappedValue == value },
            set: { selected in
                if selected { selection.wrappedValue = value }
            }
        )
    }

    private func reviewFilterRatingTitle(_ rating: ReviewRating) -> String {
        switch rating {
        case .again: return "重复"
        case .hard: return "难"
        case .good: return "良好"
        case .easy: return "易"
        }
    }
}
