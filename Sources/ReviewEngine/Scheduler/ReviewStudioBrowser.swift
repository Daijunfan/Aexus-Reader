import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

extension ReviewStudioView {
    // MARK: - 5. Card Browser Stage (cardBrowserStage)

    var cardBrowserStage: some View {
        let cards = filteredCards
        let visibleCardIDs = Set(cards.map(\.id))
        let selectedCard = browserSelectedCardID.flatMap { id in cards.first(where: { $0.id == id }) } ?? cards.first

        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                reviewBrowserHeader(cardCount: cards.count)

                if isBrowserMultiSelectEnabled {
                    reviewBrowserSelectionBar(visibleCardIDs: visibleCardIDs)
                }

                if let message = browserActionError {
                    reviewBrowserError(message)
                }

                GeometryReader { geometry in
                    let showsMetadata = geometry.size.width >= 580
                    VStack(spacing: 0) {
                        reviewBrowserColumnHeader(showsMetadata: showsMetadata)

                        Rectangle()
                            .fill(palette.divider.color)
                            .frame(height: MarginTokens.Stroke.hairline)

                        if cards.isEmpty {
                            VStack(spacing: MarginTokens.Spacing.sm) {
                                MarginMN4Icon(.libraryReview, size: 26, lineWidth: 1.38)
                                    .foregroundStyle(palette.mutedText.withOpacity(0.55).color)
                                Text("没有符合筛选条件的复习卡片")
                                    .font(MarginTokens.Typography.cardBody)
                                    .foregroundStyle(palette.mutedText.color)
                                if hasActiveReviewFilters {
                                    Button {
                                        resetReviewFilters()
                                    } label: {
                                        Text("清除筛选")
                                            .foregroundStyle(brandTint)
                                            .padding(.horizontal, MarginTokens.Spacing.sm)
                                            .padding(.vertical, 4)
                                    }
                                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                                    .accessibilityIdentifier("review.browser.clearFilters")
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView(.vertical, showsIndicators: true) {
                                LazyVStack(spacing: 0) {
                                    ForEach(cards) { card in
                                        cardBrowserRow(
                                            card: card,
                                            isSel: card.id == selectedCard?.id,
                                            showsMetadata: showsMetadata
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if let card = selectedCard {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline)

                ScrollView {
                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
                        HStack {
                            Text("卡片详情")
                                .font(MarginTokens.Typography.cardTitle)
                                .foregroundStyle(palette.primaryText.color)
                            Spacer()
                            Button {
                                currentCardID = card.id
                                openCardEditor(for: card)
                            } label: {
                                HStack(spacing: MarginTokens.Spacing.xxs) {
                                    MarginMN4Icon(.renamePencil, size: 11.5, lineWidth: 1.38)
                                    Text("编辑")
                                        .font(MarginTokens.Typography.subbarTitle)
                                }
                                .foregroundStyle(brandTint)
                                .padding(.horizontal, MarginTokens.Spacing.xs)
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                            .popover(isPresented: $isEditPopoverPresented, arrowEdge: .leading) {
                                editCardPopover(card: card)
                                    .presentationBackground(palette.cardElevatedBackground.color)
                                    .preferredColorScheme(palette.isDark ? .dark : .light)
                            }
                        }

                        VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                            Text("正面")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(palette.mutedText.color)
                            Text(card.frontTitle.isEmpty ? card.frontPrompt : card.frontTitle)
                                .font(MarginTokens.Typography.cardTitle)
                                .foregroundStyle(palette.primaryText.color)
                            if !card.clozeMarkup.isEmpty {
                                Text(card.clozeMarkup)
                                    .font(MarginTokens.Typography.microNumeric)
                                    .foregroundStyle(palette.secondaryText.color)
                                    .padding(MarginTokens.Spacing.sm)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                            .fill(palette.subtleSurface.color)
                                    )
                            }

                            reviewBrowserMediaPreview(card: card)

                            reviewContentDivider()

                            Text("背面")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(palette.mutedText.color)
                            Text(ProgressiveClozeEngine.parse(card.backContent).plainText)
                                .font(MarginTokens.Typography.cardBody)
                                .foregroundStyle(palette.secondaryText.color)
                                .lineSpacing(3)
                        }
                        .padding(MarginTokens.Spacing.lg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
                                .fill(palette.cardBackground.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
                                .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                        )

                        HStack(spacing: MarginTokens.Spacing.sm) {
                            Button {
                                isStudyingIncorrectOnly = false
                                cramCompletedIDs.remove(card.id)
                                currentCardID = card.id
                                activeTab = card.dueAt <= Date() ? .dueStage : .cramAllStage
                            } label: {
                                HStack(spacing: MarginTokens.Spacing.xxs) {
                                    MarginMN4Icon(.play, size: 11, lineWidth: 1.38)
                                    Text("进入复习")
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(brandTint)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .fill(palette.selectionFill.color)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .strokeBorder(brandTint.opacity(0.32), lineWidth: MarginTokens.Stroke.hairline)
                                )
                            }
                            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                            if reviewBrowserSourceDocumentID(for: card) != nil {
                                reviewBrowserSourceButton(
                                    "回源", icon: .excerptJumpSource,
                                    accessibilityID: "review.browser.source.document",
                                    help: "在原文中查看卡片来源"
                                ) {
                                    jumpToOriginPDF(for: card)
                                }
                            }
                            if card.sourceNodeID != nil {
                                reviewBrowserSourceButton(
                                    "脑图", icon: .mindMapFocusTarget,
                                    accessibilityID: "review.browser.source.mindMap",
                                    help: "在脑图中查看原卡片"
                                ) {
                                    jumpToOriginMindMapNode(for: card)
                                }
                            }
                        }
                    }
                    .padding(MarginTokens.Spacing.lg)
                }
                .frame(width: MarginTokens.cardInspectorWidth)
                .background(palette.sidebarBackground.color)
            }
        }
        .onAppear {
            pruneReviewBrowserSelection(to: visibleCardIDs)
        }
        .onChange(of: visibleCardIDs) { _, ids in
            pruneReviewBrowserSelection(to: ids)
        }
    }

    /// The selected browser card shares the workspace's bounded media request.
    /// Do not decode attachments again or display the prior selection's image.
    @ViewBuilder
    private func reviewBrowserMediaPreview(card: Flashcard) -> some View {
        let resourcesReady = reviewCardResources.cardID == card.id
        let excerpt = card.sourceExcerptID.flatMap { id in
            reviewExcerpts(for: card).first { $0.id == id }
        }
        let expectsAttachment = [card.imagePath, excerpt?.imagePath].contains { path in
            !(path?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        let attachment = resourcesReady ? reviewCardResources.image : nil
        let sourceCrop = expectsAttachment ? nil : reviewBrowserSourceCrop(for: card)
        if let image = attachment ?? sourceCrop {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                Text(attachment == nil ? "原文摘录" : "图片")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control))
                    .accessibilityLabel(attachment == nil ? "当前卡片的原文摘录预览" : "当前复习卡片的图片")
                    .accessibilityIdentifier("review.browser.media.image")
            }
        } else if expectsAttachment {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                Text("图片")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
                if resourcesReady && reviewCardResourceTask == nil {
                    Text("图片已丢失或无法读取")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .accessibilityIdentifier("review.browser.media.unavailable")
                } else {
                    ProgressView("正在读取卡片图片…")
                        .controlSize(.small)
                        .font(MarginTokens.Typography.caption)
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .accessibilityIdentifier("review.browser.media.loading")
                }
            }
        }
    }

    private func reviewBrowserSourceCrop(for card: Flashcard) -> NSImage? {
        guard let documentID = card.documentID,
              let document = store.documents.first(where: { $0.id == documentID }),
              document.format == .pdf else { return nil }
        let key = ReviewSourceSnippetCache.cropCacheKey(
            docID: documentID,
            pageIndex: Self.normalizedPageIndex(card.pageIndex, pageCount: document.pageCount),
            highlightRect: card.highlightRect,
            colorIndex: card.colorIndex,
            themePreset: store.theme,
            preserveImageColors: store.darkModePreserveImageColors
        )
        guard sourceCropRequestKey == key else { return nil }
        return sourceCropImage
    }

    private func reviewBrowserSourceDocumentID(for card: Flashcard) -> String? {
        if let documentID = card.documentID { return documentID }
        if let excerptID = card.sourceExcerptID,
           let excerpt = reviewExcerpts(for: card).first(where: { $0.id == excerptID }) {
            return excerpt.documentID
        }
        return card.sourceNodeID.flatMap { id in
            reviewNodes(for: card).first { $0.id == id }?.documentID
        }
    }

    private func reviewBrowserSourceButton(
        _ title: String,
        icon: MarginMN4IconKind,
        accessibilityID: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.xxs) {
                MarginMN4Icon(icon, size: 12, lineWidth: 1.38)
                Text(title)
            }
            .font(MarginTokens.Typography.subbarTitle)
            .foregroundStyle(palette.primaryText.color)
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: 28)
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .secondary(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(accessibilityID)
    }

    private func reviewBrowserHeader(cardCount: Int) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.md) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(.search, size: 12, lineWidth: 1.38)
                        .foregroundStyle(palette.mutedText.color)
                    TextField("搜索卡片标题、正文或 #标签", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.primaryText.color)
                        .accessibilityLabel("搜索复习卡片")
                    if !searchQuery.isEmpty {
                        Button { searchQuery = "" } label: {
                            MarginMN4Icon(.closeCross, size: 10, lineWidth: 1.38)
                                .foregroundStyle(palette.mutedText.color)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))
                        .accessibilityLabel("清除卡片搜索")
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.md)
                .frame(maxWidth: .infinity, minHeight: 25, maxHeight: 25)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(palette.subtleSurface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                )

                Text("共 \(cardCount) 张")
                    .font(MarginTokens.Typography.shelfItemMeta)
                    .foregroundStyle(palette.mutedText.color)
                    .fixedSize()
                    .accessibilityLabel("当前显示 \(cardCount) 张卡片")
            }
            .padding(.horizontal, MarginTokens.Spacing.lg)
            .frame(height: MarginTokens.mindMapSubToolbarHeight)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: MarginTokens.Spacing.lg) {
                    reviewSortMenu
                    reviewFilterMenu

                    Button {
                        isBrowserCompact.toggle()
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            MarginMN4Icon(.listView, size: 13, lineWidth: 1.38)
                            Text("单行显示")
                        }
                        .foregroundStyle(isBrowserCompact ? brandTint : palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .frame(height: 24)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette, isActive: isBrowserCompact), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                    .accessibilityValue(isBrowserCompact ? "已开启" : "已关闭")
                    .accessibilityIdentifier("review.browser.compact")
                    .help(isBrowserCompact ? "显示卡片问题预览" : "将卡片收起为单行")

                    Button {
                        isBrowserMultiSelectEnabled.toggle()
                        if !isBrowserMultiSelectEnabled {
                            browserSelectedCardIDs.removeAll()
                        }
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            MarginMN4Icon(
                                isBrowserMultiSelectEnabled ? .selectionCircleOn : .selectionCircleOff,
                                size: 13,
                                lineWidth: 1.38
                            )
                            Text(isBrowserMultiSelectEnabled ? "完成选择" : "多选")
                        }
                        .foregroundStyle(isBrowserMultiSelectEnabled ? brandTint : palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .frame(height: 24)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette, isActive: isBrowserMultiSelectEnabled), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                    .accessibilityIdentifier("review.browser.multiselect")
                    .help("选择多张卡片进行批量操作")
                }
                .font(MarginTokens.Typography.subbarTitle)
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .frame(height: MarginTokens.mindMapSubToolbarHeight)
            }
            .frame(height: MarginTokens.mindMapSubToolbarHeight)
        }
        .background(palette.sidebarBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
        }
    }

    private func reviewBrowserSelectionBar(visibleCardIDs: Set<String>) -> some View {
        let selectedIDs = browserSelectedCardIDs.intersection(visibleCardIDs)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: MarginTokens.Spacing.md) {
                Text("已选 \(selectedIDs.count) / \(visibleCardIDs.count)")
                    .foregroundStyle(palette.mutedText.color)

                Button("全选当前结果") {
                    browserSelectedCardIDs = visibleCardIDs
                }
                .disabled(visibleCardIDs.isEmpty || selectedIDs == visibleCardIDs)
                .accessibilityIdentifier("review.browser.selectAllVisible")

                Button("取消选择") {
                    browserSelectedCardIDs.removeAll()
                }
                .disabled(selectedIDs.isEmpty)

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline, height: 14)

                Button("星标") {
                    setReviewBrowserStars(true, requestedIDs: selectedIDs)
                }
                .disabled(selectedIDs.isEmpty || selectedIDs.isSubset(of: starredCardIDs))

                Button("取消星标") {
                    setReviewBrowserStars(false, requestedIDs: selectedIDs)
                }
                .disabled(selectedIDs.isEmpty || selectedIDs.isDisjoint(with: starredCardIDs))

                Button(role: .destructive) {
                    removeReviewBrowserCards(requestedIDs: selectedIDs)
                } label: {
                    Text("从复习移除")
                }
                .disabled(selectedIDs.isEmpty)
                .accessibilityIdentifier("review.browser.removeSelected")
                .help("从复习卡片组移除选中卡片，保留原始笔记")
            }
            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.97))
            .font(MarginTokens.Typography.caption)
            .padding(.horizontal, MarginTokens.Spacing.lg)
            .frame(height: 32)
        }
        .frame(height: 32)
        .background(palette.subtleSurface.color)
    }

    private func reviewBrowserError(_ message: String) -> some View {
        HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
            MarginMN4Icon(.infoCircle, size: 13, lineWidth: 1.38)
                .foregroundStyle(palette.statusWarning.color)
                .accessibilityHidden(true)
            Text(message)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.primaryText.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button { browserActionError = nil } label: {
                MarginMN4Icon(.closeCross, size: 10, lineWidth: 1.38)
                    .foregroundStyle(palette.mutedText.color)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))
            .accessibilityLabel("关闭复习操作错误提示")
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .background(palette.subtleSurface.color)
        .accessibilityElement(children: .contain)
    }

    private func reviewBrowserColumnHeader(showsMetadata: Bool) -> some View {
        HStack(spacing: MarginTokens.Spacing.md) {
            if isBrowserMultiSelectEnabled {
                Color.clear.frame(width: 16, height: 1)
                    .accessibilityHidden(true)
            }
            Text("正面（问题）")
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsMetadata {
                Text("卡片组")
                    .frame(width: 100, alignment: .leading)
                Text("题型")
                    .frame(width: 64, alignment: .leading)
                Text("状态")
                    .frame(width: 52, alignment: .leading)
            }
            Text("下次复习")
                .frame(width: 88, alignment: .trailing)
        }
        .font(MarginTokens.Typography.sectionHeader)
        .foregroundStyle(palette.mutedText.color)
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .frame(height: 28)
        .background(palette.subtleSurface.color)
    }

    private func cardBrowserRow(card: Flashcard, isSel: Bool, showsMetadata: Bool) -> some View {
        let isBatchSelected = browserSelectedCardIDs.contains(card.id)
        let isHighlighted = isBrowserMultiSelectEnabled ? isBatchSelected : isSel
        let title = card.frontTitle.isEmpty ? card.frontPrompt : card.frontTitle
        let prompt = reviewBrowserQuestionPreview(card)
        let modeFG: Color = card.questionMode == .cloze ? brandTint : palette.secondaryText.color
        let dueFG: Color = card.dueAt <= Date() ? palette.statusWarning.color : palette.mutedText.color

        return VStack(spacing: 0) {
            Button {
                browserSelectedCardID = card.id
                if isBrowserMultiSelectEnabled {
                    if !browserSelectedCardIDs.insert(card.id).inserted {
                        browserSelectedCardIDs.remove(card.id)
                    }
                }
            } label: {
                HStack(spacing: MarginTokens.Spacing.md) {
                    if isBrowserMultiSelectEnabled {
                        MarginMN4Icon(
                            isBatchSelected ? .selectionCircleOn : .selectionCircleOff,
                            size: 16,
                            lineWidth: 1.38
                        )
                        .foregroundStyle(isBatchSelected ? brandTint : palette.mutedText.color)
                        .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            Circle()
                                .fill(MarginTokens.swatch(card.colorIndex).cardHeader.color)
                                .frame(width: 6.5, height: 6.5)
                                .accessibilityHidden(true)
                            Text(title.isEmpty ? "未命名卡片" : title)
                                .font(.system(size: 12.5, weight: isHighlighted ? .semibold : .regular))
                                .foregroundStyle(palette.primaryText.color)
                                .lineLimit(isBrowserCompact ? 1 : 2)
                            if starredCardIDs.contains(card.id) {
                                MarginMN4Icon(.star, size: 10, lineWidth: 1.38)
                                    .foregroundStyle(brandTint)
                                    .accessibilityHidden(true)
                            }
                        }

                        if !isBrowserCompact {
                            if !prompt.isEmpty && prompt != title {
                                Text(prompt)
                                    .font(MarginTokens.Typography.caption)
                                    .foregroundStyle(palette.secondaryText.color)
                                    .lineLimit(2)
                            }
                            if !showsMetadata {
                                Text("\(card.deckName) · \(shortQuestionModeTitle(card.questionMode))")
                                    .font(MarginTokens.Typography.microNumeric)
                                    .foregroundStyle(palette.mutedText.color)
                                    .lineLimit(1)
                            }
                            if !card.tags.isEmpty {
                                Text(card.tags.map { $0.hasPrefix("#") ? $0 : "#\($0)" }.joined(separator: "  "))
                                    .font(MarginTokens.Typography.microNumeric)
                                    .foregroundStyle(palette.mutedText.color)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if showsMetadata {
                        Text(card.deckName)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .lineLimit(1)
                            .frame(width: 100, alignment: .leading)

                        Text(shortQuestionModeTitle(card.questionMode))
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(modeFG)
                            .frame(width: 64, alignment: .leading)

                        Text(card.state.displayTitle)
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(stateBadgeColor(card.state))
                            .frame(width: 52, alignment: .leading)
                    }

                    VStack(alignment: .trailing, spacing: MarginTokens.Spacing.xxs) {
                        Text(dueRelativeLabel(card.dueAt))
                            .foregroundStyle(dueFG)
                        if !showsMetadata && !isBrowserCompact {
                            Text(card.state.displayTitle)
                                .foregroundStyle(stateBadgeColor(card.state))
                        }
                    }
                    .font(MarginTokens.Typography.microNumeric)
                    .frame(width: 88, alignment: .trailing)
                }
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .padding(.vertical, isBrowserCompact ? 0 : MarginTokens.Spacing.sm)
                .frame(minHeight: isBrowserCompact ? 36 : 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .row(palette: palette, isSelected: isHighlighted), cornerRadius: 0, pressedScale: 0.995))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title.isEmpty ? "未命名卡片" : title)
            .accessibilityValue(
                "\(isHighlighted ? "已选中，" : "")\(starredCardIDs.contains(card.id) ? "已星标，" : "")\(card.deckName)，\(card.state.displayTitle)，\(dueRelativeLabel(card.dueAt))"
            )
            .accessibilityHint(isBrowserMultiSelectEnabled ? "选择或取消这张卡片" : "查看卡片详情")
            .accessibilityAddTraits(isHighlighted ? .isSelected : [])
            .contextMenu {
                Button("立即复习此卡片") {
                    isStudyingIncorrectOnly = false
                    cramCompletedIDs.remove(card.id)
                    currentCardID = card.id
                    activeTab = card.dueAt <= Date() ? .dueStage : .cramAllStage
                }
                Button("编辑卡片…") {
                    browserSelectedCardID = card.id
                    currentCardID = card.id
                    openCardEditor(for: card)
                }
                if card.sourceNodeID != nil {
                    Button("在脑图中查看原卡片") {
                        jumpToOriginMindMapNode(for: card)
                    }
                    .accessibilityIdentifier("review.browser.row.source.mindMap")
                }
                Button(starredCardIDs.contains(card.id) ? "取消星标" : "添加星标") {
                    setReviewBrowserStars(!starredCardIDs.contains(card.id), requestedIDs: [card.id])
                }
                Button("重置为今日到期") {
                    makeReviewBrowserCardDueNow(cardID: card.id)
                }
                Divider()
                Button(role: .destructive) {
                    removeReviewBrowserCards(requestedIDs: [card.id])
                } label: {
                    Text("从复习移除")
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
        }
    }

    private func reviewBrowserQuestionPreview(_ card: Flashcard) -> String {
        if !card.clozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ProgressiveClozeEngine.maskedPlainPreview(card.clozeMarkup)
        }
        return ProgressiveClozeEngine.maskedPlainPreview(card.frontPrompt)
    }

    private func pruneReviewBrowserSelection(to visibleIDs: Set<String>) {
        browserSelectedCardIDs.formIntersection(visibleIDs)
        if let selectedID = browserSelectedCardID, !visibleIDs.contains(selectedID) {
            browserSelectedCardID = filteredCards.first?.id
        }
    }

    private func reviewBrowserVisibleTargets(_ requestedIDs: Set<String>) -> [Flashcard] {
        // Re-check the current scope when an action is invoked, not only when its
        // button was rendered. Hidden cards never join a browser batch operation.
        filteredCards.filter { requestedIDs.contains($0.id) }
    }

    private func persistReviewBrowserStars(_ ids: Set<String>) throws {
        let data = try JSONEncoder().encode(ids.sorted())
        let json = String(decoding: data, as: UTF8.self)
        store.database.setSetting(json, forKey: "review.starred.cardIDs")
        // The shared settings API is nonthrowing; verify it before committing UI state.
        guard store.database.getSetting(forKey: "review.starred.cardIDs") == json else {
            throw ReviewBrowserPersistenceError.starredCards
        }
    }

    private func setReviewBrowserStars(_ shouldStar: Bool, requestedIDs: Set<String>) {
        let targets = reviewBrowserVisibleTargets(requestedIDs)
        guard !targets.isEmpty else { return }
        let targetIDs = Set(targets.map(\.id))
        var updatedStarredIDs = starredCardIDs
        if shouldStar {
            updatedStarredIDs.formUnion(targetIDs)
        } else {
            updatedStarredIDs.subtract(targetIDs)
        }
        guard updatedStarredIDs != starredCardIDs else { return }

        do {
            try persistReviewBrowserStars(updatedStarredIDs)
            starredCardIDs = updatedStarredIDs
            browserActionError = nil
            pruneReviewBrowserSelection(to: Set(filteredCards.map(\.id)))
            store.showToast(shouldStar ? "已星标 \(targets.count) 张卡片" : "已取消 \(targets.count) 张卡片的星标")
        } catch {
            browserActionError = "保存星标失败：\(error.localizedDescription)"
        }
    }

    private func removeReviewBrowserCards(requestedIDs: Set<String>) {
        let targets = reviewBrowserVisibleTargets(requestedIDs)
        guard !targets.isEmpty else { return }
        let targetIDs = Set(targets.map(\.id))
        let updatedStarredIDs = starredCardIDs.subtracting(targetIDs)

        do {
            try store.database.inTransaction {
                for card in targets {
                    // Only the review record is removed. No source node, excerpt,
                    // document, or study-set deletion is performed here.
                    try store.database.deleteFlashcard(id: card.id)
                }
                if updatedStarredIDs != starredCardIDs {
                    try persistReviewBrowserStars(updatedStarredIDs)
                }
            }
            discardReviewUndo(for: targetIDs)
            starredCardIDs = updatedStarredIDs
            cramCompletedIDs.subtract(targetIDs)
            sessionIncorrectCardIDs.subtract(targetIDs)
            browserSelectedCardIDs.subtract(targetIDs)
            if let selectedID = browserSelectedCardID, targetIDs.contains(selectedID) {
                browserSelectedCardID = nil
            }
            if let selectedID = currentCardID, targetIDs.contains(selectedID) {
                currentCardID = nil
            }
            browserActionError = nil
            store.reloadAll()
            pruneReviewBrowserSelection(to: Set(filteredCards.map(\.id)))
            syncCurrentCardSelection()
            store.showToast("已从复习移除 \(targets.count) 张卡片，原笔记保留")
        } catch {
            browserActionError = "移除复习卡片失败：\(error.localizedDescription)"
        }
    }

    private func makeReviewBrowserCardDueNow(cardID: String) {
        let targets = reviewBrowserVisibleTargets([cardID])
        guard var card = targets.first else { return }
        card.dueAt = Date()
        do {
            try store.database.upsertFlashcard(card)
            discardReviewUndo(for: [card.id])
            cramCompletedIDs.remove(card.id)
            browserActionError = nil
            store.reloadAll()
            syncCurrentCardSelection()
            store.showToast("已将此卡片设为今日到期")
        } catch {
            browserActionError = "修改复习时间失败：\(error.localizedDescription)"
        }
    }
}

private enum ReviewBrowserPersistenceError: LocalizedError {
    case starredCards

    var errorDescription: String? {
        switch self {
        case .starredCards:
            return "星标状态未能保存，请重试。"
        }
    }
}
