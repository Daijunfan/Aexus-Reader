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
    // MARK: - 3. MarginNote 4 Immersive Flashcard Flip Stage (immersiveReviewStage)

    var immersiveReviewStage: some View {
        GeometryReader { outerGeo in
            let showLeft = isLeftSidebarOpen && outerGeo.size.width >= (isRightContextOpen ? 1120 : 860)
            let showRight = isRightContextOpen && outerGeo.size.width >= 820
            let floatingRight = isRightContextOpen && !showRight
            let floatingLeft = isLeftSidebarOpen && !showLeft && !floatingRight

            ZStack {
                HStack(spacing: 0) {
                    if showLeft {
                        leftQueueSidebar
                            .frame(width: MarginTokens.Review.queueSidebarWidth)
                        Rectangle()
                            .fill(palette.divider.color)
                            .frame(width: MarginTokens.Stroke.hairline)
                    }

                    GeometryReader { stageGeo in
                        if let card = currentCard {
                            let paperWidth = max(0, stageGeo.size.width * MarginTokens.Review.cardStageWidthFraction)
                            let verticalSpacing = MarginTokens.Review.cardStageVerticalPadding
                            let stageChromeHeight = MarginTokens.Review.contextSwitcherHeight
                                + MarginTokens.Review.actionBarHeight
                                + (verticalSpacing * 4)
                                + 20
                            let paperHeight = max(MarginTokens.Review.cardStageMinimumHeight, stageGeo.size.height - stageChromeHeight)

                            VStack(spacing: verticalSpacing) {
                                Group {
                                    if isBackRevealed || isRightContextOpen {
                                        reviewContextSwitcher(card: card)
                                            .transition(.opacity)
                                    } else {
                                        Color.clear
                                    }
                                }
                                .frame(height: MarginTokens.Review.contextSwitcherHeight)

                                ZStack {
                                    flashcardPaperView(
                                        card: card,
                                        maxCardHeight: paperHeight
                                    )
                                    .background(
                                        GeometryReader { cardGeo in
                                            Color.clear
                                                .onAppear {
                                                    updateCardStageSize(cardGeo.size)
                                                }
                                                .onChange(of: cardGeo.size) { _, newSize in
                                                    updateCardStageSize(newSize)
                                                }
                                        }
                                    )
                                    .opacity(cardFlipSession == nil ? 1 : 0)
                                    .overlay {
                                        if let flipSession = cardFlipSession {
                                            ReviewCard3DFlipHostView(session: flipSession) {
                                                cardFlipSession = nil
                                            }
                                        }
                                    }
                                    .id(card.id)
                                    .transition(cardHandoffTransition)
                                }
                                .frame(width: paperWidth, height: paperHeight)

                                Group {
                                    if isBackRevealed {
                                        bottomFourGradeRatingBar(card: card)
                                            .transition(.opacity)
                                    } else {
                                        let progressiveStep = progressiveClozeProgress
                                        let primaryLabel = progressiveStep.map {
                                            "揭示下一处 (\($0.revealedGroups + 1)/\($0.totalGroups))"
                                        } ?? "显示答案"
                                        let primaryHelp = progressiveStep != nil
                                            ? "逐项揭示下一处挖空 (Space)"
                                            : "翻转卡片查看答案 (Space)"
                                        Button {
                                            handlePrimaryRevealAction()
                                        } label: {
                                            HStack(spacing: MarginTokens.Spacing.sm) {
                                                Text(primaryLabel)
                                                    .font(.system(size: 13, weight: .semibold))
                                                Text("Space")
                                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                                    .padding(.horizontal, 5.5)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                            .fill(palette.onAccentForeground.color.opacity(0.18))
                                                    )
                                            }
                                            .foregroundStyle(palette.onAccentForeground.color)
                                            .padding(.horizontal, MarginTokens.Spacing.xxl)
                                            .frame(height: MarginTokens.Review.actionBarHeight)
                                        }
                                        .buttonStyle(MN4ReviewTactileButtonStyle(
                                            surface: .accent(palette: palette),
                                            cornerRadius: MarginTokens.Radius.control,
                                            pressedScale: 0.975
                                        ))
                                        .accessibilityIdentifier("review.showAnswer")
                                        .mn4LiveTestableControl(id: "review.showAnswer", label: primaryLabel) {
                                            handlePrimaryRevealAction()
                                        }
                                        .help(primaryHelp)
                                    }
                                }
                                .frame(height: MarginTokens.Review.actionBarHeight)
                            }
                            .frame(width: paperWidth)
                            .padding(.vertical, verticalSpacing)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        } else {
                            queueCompletedHeroView
                                .background(palette.windowBackground.color)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(reviewStageFill)
                    .clipped()

                    if showRight {
                        Rectangle()
                            .fill(palette.divider.color)
                            .frame(width: MarginTokens.Stroke.hairline)
                        rightOriginContextDrawer
                            .frame(width: MarginTokens.cardInspectorWidth)
                    }
                }

                if floatingLeft || floatingRight {
                    palette.darkFloatingHUD.color
                        .opacity(0.24)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                                isLeftSidebarOpen = false
                                isRightContextOpen = false
                            }
                        }
                        .accessibilityLabel("关闭复习侧栏")

                    HStack(spacing: 0) {
                        if floatingLeft {
                            leftQueueSidebar
                                .frame(width: min(MarginTokens.Review.floatingQueueMaxWidth, max(0, outerGeo.size.width - 32)))
                                .overlay(alignment: .trailing) {
                                    Rectangle()
                                        .fill(palette.divider.color)
                                        .frame(width: MarginTokens.Stroke.hairline)
                                }
                                .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
                                .transition(.move(edge: .leading).combined(with: .opacity))
                            Spacer(minLength: 0)
                        } else {
                            Spacer(minLength: 0)
                            rightOriginContextDrawer
                                .frame(width: min(MarginTokens.cardInspectorWidth, max(0, outerGeo.size.width - 32)))
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(palette.divider.color)
                                        .frame(width: MarginTokens.Stroke.hairline)
                                }
                                .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .clipped()
        }
    }

    private func updateCardStageSize(_ size: CGSize) {
        guard size.width > 32, size.height > 32 else { return }
        if abs(lastCardStageSize.width - size.width) > 0.5 || abs(lastCardStageSize.height - size.height) > 0.5 {
            lastCardStageSize = size
        }
    }

    private var cardHandoffTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    private var reviewStageFill: Color {
        isIndependentReviewWorkspace ? palette.readerBackdrop.color : MarginTokens.Review.stageBackground.color
    }
    var reviewToolbarFill: Color {
        isIndependentReviewWorkspace ? palette.toolbarBackground.color : MarginTokens.Review.toolbarBackground.color
    }
    var reviewStageForeground: Color {
        isIndependentReviewWorkspace ? palette.primaryText.color : MarginTokens.Review.stageForeground.color
    }

    private func reviewContextSwitcher(card: Flashcard) -> some View {
        HStack(spacing: 0) {
            ForEach(ReviewRightDrawerTab.allCases) { tab in
                let isSelected = isContextSegmentSelected(tab)
                let isAvailable = isContextSegmentAvailable(tab, for: card)
                reviewContextSegment(
                    tab.compactTitle,
                    tab: tab,
                    selected: isSelected,
                    available: isAvailable
                ) {
                    selectReviewContextTab(tab)
                }
            }
        }
        .padding(1)
        .background(palette.segmentedTrack.color, in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .stroke(palette.divider.withOpacity(0.75).color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("复习上下文")
    }

    private func isContextSegmentSelected(_ tab: ReviewRightDrawerTab) -> Bool {
        if tab == .sourceCard {
            return !isRightContextOpen || rightDrawerTab == .sourceCard
        }
        return isRightContextOpen && rightDrawerTab == tab
    }

    private func isContextSegmentAvailable(_ tab: ReviewRightDrawerTab, for card: Flashcard) -> Bool {
        switch tab {
        case .sourceCard:
            return true
        case .mindMapPosition:
            return card.sourceNodeID != nil
        case .originalBookPDF:
            return card.documentID != nil
        case .dualSplit:
            return card.sourceNodeID != nil && card.documentID != nil
        }
    }

    private func selectReviewContextTab(_ tab: ReviewRightDrawerTab) {
        switch tab {
        case .sourceCard:
            withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                rightDrawerTab = .sourceCard
                isRightContextOpen = false
            }
        case .mindMapPosition:
            withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                isLeftSidebarOpen = false
                rightDrawerTab = .mindMapPosition
                isRightContextOpen = true
            }
        case .originalBookPDF:
            withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                isLeftSidebarOpen = false
                rightDrawerTab = .originalBookPDF
                isRightContextOpen = true
            }
            loadSourceCropPreview(preferSynchronous: true)
        case .dualSplit:
            withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                isLeftSidebarOpen = false
                rightDrawerTab = .dualSplit
                isRightContextOpen = true
            }
            loadSourceCropPreview(preferSynchronous: true)
        }
    }

    private func reviewContextSegment(
        _ title: String,
        tab: ReviewRightDrawerTab,
        selected: Bool,
        available: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(available ? palette.primaryText.color : palette.mutedText.color)
                .frame(width: MarginTokens.Review.contextSegmentWidth, height: MarginTokens.Review.contextSwitcherHeight - 2)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                            .fill(palette.segmentedActiveThumb.color)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: selected ? .custom : .ghost(palette: palette),
            cornerRadius: MarginTokens.Radius.segmentedThumb,
            pressedScale: 0.97
        ))
        .disabled(!available)
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityValue(selected ? "已选中" : "未选中")
        .accessibilityIdentifier("review.context.tab.\(tab.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 3A. Left Collapsible Queue Sidebar (224pt)

    private var leftQueueSidebar: some View {
        let queue = activeQueueCards

        return VStack(spacing: 0) {
            VStack(spacing: MarginTokens.Spacing.sm) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MN4ReviewVectorGlyph(kind: .reviewQueue, size: 12.5, lineWidth: 1.38)
                        .foregroundStyle(palette.secondaryText.color)
                    Text("复习队列")
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.primaryText.color)
                    Spacer()
                    Text("\(queue.count) \(MarginMN4Strings.Review.dueBadgeSuffix)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(queue.isEmpty ? palette.mutedText.color : palette.statusWarning.color)
                }

                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(.search, size: 11.5, lineWidth: 1.38)
                        .foregroundStyle(palette.mutedText.color)
                    TextField("筛选复习队列", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.primaryText.color)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            MarginMN4Icon(.closeCross, size: 9.5, lineWidth: 1.38)
                                .foregroundStyle(palette.mutedText.color)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro))
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .frame(height: 25)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(palette.subtleSurface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: MarginTokens.Spacing.xxs) {
                        miniFilterChip(title: "全部", active: selectedModeFilter == nil && selectedColorFilter == nil && selectedTagFilter == nil && searchQuery.isEmpty && !filterStarredOnly) {
                            selectedModeFilter = nil
                            selectedColorFilter = nil
                            selectedTagFilter = nil
                            searchQuery = ""
                            filterStarredOnly = false
                        }
                        miniFilterChip(title: "挖空", active: selectedModeFilter == .cloze) {
                            selectedModeFilter = (selectedModeFilter == .cloze) ? nil : .cloze
                        }
                        miniFilterChip(title: "问答", active: selectedModeFilter == .titleToContent) {
                            selectedModeFilter = (selectedModeFilter == .titleToContent) ? nil : .titleToContent
                        }
                        if !starredCardIDs.isEmpty {
                            miniFilterChip(title: "重点 \(starredCardIDs.count)", active: filterStarredOnly) {
                                filterStarredOnly.toggle()
                            }
                        }
                        if !availableTags.isEmpty {
                            MN4CustomPopoverButton(
                                palette: palette,
                                arrowEdge: .bottom,
                                minWidth: 164,
                                sections: {
                                    let clearSection = MN4PopoverMenuSection(id: "all", items: [
                                        MN4PopoverMenuItem(id: "all-tags", title: "不限标签", isSelected: selectedTagFilter == nil) {
                                            selectedTagFilter = nil
                                        }
                                    ])
                                    let tagItems = availableTags.map { tag in
                                        MN4PopoverMenuItem(
                                            id: "tag-\(tag)",
                                            title: tag.hasPrefix("#") ? tag : "#\(tag)",
                                            iconKind: .libraryTag,
                                            isSelected: selectedTagFilter == tag
                                        ) { selectedTagFilter = tag }
                                    }
                                    return [clearSection, MN4PopoverMenuSection(id: "tags", items: tagItems)]
                                }
                            ) {
                                Text(selectedTagFilter.map { tag in tag.hasPrefix("#") ? tag : "#\(tag)" } ?? "#标签")
                                    .font(MarginTokens.Typography.microNumeric)
                                    .foregroundStyle(selectedTagFilter != nil ? brandTint : palette.secondaryText.color)
                                    .padding(.horizontal, MarginTokens.Spacing.xs)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(selectedTagFilter != nil ? palette.selectionFill.color : Color.clear)
                                    )
                            }
                        }
                    }
                }
            }
            .padding(MarginTokens.Spacing.md)
            .background(palette.sidebarBackground.color)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            if queue.isEmpty {
                VStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(.checkmark, size: 18, lineWidth: 1.38)
                        .foregroundStyle(palette.mutedText.withOpacity(0.6).color)
                    Text("当前队列为空")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.sidebarBackground.color)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 2) {
                            ForEach(queue) { item in
                                reviewQueueCardRow(item)
                            }
                        }
                        .padding(MarginTokens.Spacing.xs)
                    }
                    .background(palette.sidebarBackground.color)
                    .onChange(of: currentCardID) { _, newID in
                        if let newID {
                            withAnimation(reviewAnimation(MarginTokens.Motion.quickFade)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }


    private func reviewQueueCardRow(_ item: Flashcard) -> some View {
        let isCurrent: Bool = item.id == currentCard?.id
        let swatch: Color = MarginTokens.swatch(item.colorIndex).cardHeader.color
        let pageLabel: String? = item.pageIndex.map { (pageIndex: Int) -> String in
            let normalizedIndex: Int = Self.normalizedPageIndex(pageIndex, pageCount: nil)
            return "p.\(normalizedIndex + 1)"
        }
        return Button {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.cardChoreography, reduceMotion: reduceMotion)) {
                currentCardID = item.id
            }
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Circle()
                    .fill(swatch)
                    .frame(width: 6.5, height: 6.5)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.frontTitle.isEmpty ? item.frontPrompt : item.frontTitle)
                        .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)

                    HStack(spacing: MarginTokens.Spacing.xs) {
                        if let pageLabel {
                            Text(pageLabel)
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(palette.mutedText.color)
                        }
                        Spacer(minLength: 0)
                        Text(item.state.displayTitle)
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(stateBadgeColor(item.state))
                    }
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .padding(.vertical, MarginTokens.Spacing.xs)
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: .row(palette: palette, isSelected: isCurrent),
            cornerRadius: MarginTokens.Radius.control,
            pressedScale: 0.985
        ))
        .id(item.id)
    }

    private func miniFilterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? palette.primaryText.color : palette.secondaryText.color)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(active ? palette.segmentedActiveThumb.color : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .stroke(active ? palette.cardBorder.color : Color.clear, lineWidth: MarginTokens.Stroke.hairline)
                )
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: active ? .custom : .ghost(palette: palette),
            cornerRadius: MarginTokens.Radius.micro,
            pressedScale: 0.97
        ))
    }

    // MARK: - 3B. Review Paper Surface

    private func flashcardPaperView(
        card: Flashcard,
        maxCardHeight: CGFloat = 560.0
    ) -> some View {
        let swatch = MarginTokens.swatch(card.colorIndex)
        let isStarred = starredCardIDs.contains(card.id)
        let linkedNode = card.sourceNodeID.flatMap { nid in
            reviewNodes(for: card).first(where: { $0.id == nid })
        }
        let linkedExcerpt = card.sourceExcerptID.flatMap { eid in
            reviewExcerpts(for: card).first(where: { $0.id == eid })
        }
        let linkedDoc = card.documentID.flatMap { did in
            store.documents.first(where: { $0.id == did })
        }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                cardGhostActionIcon(
                    id: "card.star",
                    isActive: isStarred,
                    activeTint: palette.statusWarning.color,
                    help: isStarred ? "取消星标重点 (F)" : "标记星标重点卡片 (F)"
                ) {
                    toggleStarCard(card.id)
                } content: {
                    if isStarred {
                        MN4ReviewVectorGlyph(kind: .starFilled, size: 17, lineWidth: 1.5)
                    } else {
                        MarginMN4Icon(.star, size: 17)
                    }
                }

                Spacer(minLength: MarginTokens.Spacing.sm)

                cardGhostActionIcon(
                    id: "card.edit",
                    isActive: isEditPopoverPresented,
                    help: "编辑卡片内容与挖空 (E)"
                ) {
                    openCardEditor(for: card)
                } content: {
                    MarginMN4Icon(.renamePencil, size: 17)
                }
                .popover(isPresented: $isEditPopoverPresented, arrowEdge: .bottom) {
                    editCardPopover(card: card)
                        .presentationBackground(palette.cardElevatedBackground.color)
                        .preferredColorScheme(palette.isDark ? .dark : .light)
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.lg)
            .frame(height: 34)

            ScrollView(.vertical, showsIndicators: true) {
                flashcardAdaptiveBodyContent(
                    card: card,
                    swatch: swatch,
                    accentBarColor: swatch.cardHeader.color,
                    linkedNode: linkedNode,
                    linkedExcerpt: linkedExcerpt,
                    linkedDoc: linkedDoc,
                    minFrontBodyHeight: nil
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .padding(.bottom, MarginTokens.Spacing.xl)
                .frame(minHeight: max(0, maxCardHeight - 34), alignment: .topLeading)
                .background {
                    palette.cardElevatedBackground.color
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if !isBackRevealed { handlePrimaryRevealAction() }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: maxCardHeight, alignment: .topLeading)
        .background {
            ReviewFlashcardNativeBoundsMarker(
                isReady: reviewCardResources.cardID == card.id
            ).allowsHitTesting(false)
        }
        .background(palette.cardElevatedBackground.color)
        .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .strokeBorder(
                    palette.cardBorder.withOpacity(palette.isDark ? 0.72 : 0.65).color,
                    lineWidth: MarginTokens.Stroke.hairline
                )
        }
        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
        .overlay {
            if isScratchPadPresented {
                ReviewScratchPadView(
                    cardID: card.id,
                    session: reviewScratchSession,
                    palette: palette,
                    isPresented: $isScratchPadPresented
                )
                    .id(card.id)
                    .padding(.top, 34)
                    .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control))
            }
        }
        .contextMenu {
            Button(isBackRevealed ? "翻回正面" : "显示答案") {
                toggleReviewCardFace()
            }
            Button(isStarred ? "取消星标" : "标记星标") {
                toggleStarCard(card.id)
            }
            Button("编辑卡片") {
                openCardEditor(for: card)
            }
            Button("朗读卡片") {
                speakCardAloud(card)
            }
            Divider()
            if linkedDoc != nil {
                Button("回到文档中的原文") {
                    jumpToOriginPDF(for: card)
                }
            }
            if linkedNode != nil {
                Button("在脑图中定位") {
                    jumpToOriginMindMapNode(for: card)
                }
            }
            Button("推迟至明日") {
                buryCurrentCardForTomorrow(card: card)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(reviewCardResources.cardID == card.id
            ? "review.flashcardCard" : "review.flashcardCard.loading")
    }

    /// Static (non-scrolling) card surface matching `flashcardPaperView` pixel-for-pixel for 2× Retina 3D flip faces.
    func flashcardFlipSnapshotFace(card: Flashcard, showingBack: Bool, size: CGSize) -> some View {
        let swatch = MarginTokens.swatch(card.colorIndex)
        let isStarred = starredCardIDs.contains(card.id)
        let linkedNode = card.sourceNodeID.flatMap { nid in
            reviewNodes(for: card).first(where: { $0.id == nid })
        }
        let linkedDoc = card.documentID.flatMap { did in
            store.documents.first(where: { $0.id == did })
        }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Group {
                    if isStarred {
                        MN4ReviewVectorGlyph(kind: .starFilled, size: 17, lineWidth: 1.5)
                            .foregroundStyle(palette.statusWarning.color)
                    } else {
                        MarginMN4Icon(.star, size: 17)
                            .foregroundStyle(palette.secondaryText.color)
                    }
                }
                .frame(width: 28, height: 28)

                Spacer(minLength: MarginTokens.Spacing.sm)

                MarginMN4Icon(.renamePencil, size: 17)
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 28, height: 28)
            }
            .padding(.horizontal, MarginTokens.Spacing.lg)
            .frame(height: 34)

            VStack(alignment: .leading, spacing: 0) {
                let suppressFrontHeading = shouldSuppressFrontHeadingOnBack(card: card, showingBack: showingBack)
                if !suppressFrontHeading || (reviewCardResources.cardID == card.id && reviewCardResources.image != nil) {
                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                        if !suppressFrontHeading {
                            cardFrontBodyView(card: card, swatch: swatch, showingBack: showingBack)
                        }
                        if reviewCardResources.cardID == card.id,
                           let nsImg = reviewCardResources.image {
                            cardAttachedImageView(nsImg: nsImg, accentColor: swatch.cardHeader.color)
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.xxl)
                    .padding(.top, MarginTokens.Spacing.lg)
                    .padding(.bottom, showingBack ? MarginTokens.Spacing.md : MarginTokens.Spacing.lg)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }

                if showingBack {
                    cardBackBodyView(
                        card: card,
                        linkedNode: linkedNode,
                        linkedDoc: linkedDoc,
                        accentColor: swatch.cardHeader.color,
                        showTopDivider: !suppressFrontHeading || (reviewCardResources.cardID == card.id && reviewCardResources.image != nil),
                        suppressFrontDuplicate: !suppressFrontHeading
                    )
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .padding(.bottom, MarginTokens.Spacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(palette.cardElevatedBackground.color)
        .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .strokeBorder(
                    palette.cardBorder.withOpacity(palette.isDark ? 0.72 : 0.65).color,
                    lineWidth: MarginTokens.Stroke.hairline
                )
        }
    }

    private func flashcardAdaptiveBodyContent(
        card: Flashcard,
        swatch: MarginHighlightSwatch,
        accentBarColor: Color,
        linkedNode: MindMapNode?,
        linkedExcerpt: Excerpt?,
        linkedDoc: MarginDocument?,
        minFrontBodyHeight: CGFloat?
    ) -> some View {
        let suppressFrontHeading = shouldSuppressFrontHeadingOnBack(card: card, showingBack: isBackRevealed)
        let hasAttachedImage = reviewCardResources.cardID == card.id && reviewCardResources.image != nil
        return VStack(alignment: .leading, spacing: 0) {
            if !suppressFrontHeading || hasAttachedImage {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                    if !suppressFrontHeading {
                        cardFrontBodyView(card: card, swatch: swatch, showingBack: isBackRevealed)
                    }

                    if reviewCardResources.cardID == card.id,
                       let nsImg = reviewCardResources.image {
                        cardAttachedImageView(nsImg: nsImg, accentColor: accentBarColor)
                    }

                }
                .padding(.horizontal, MarginTokens.Spacing.xxl)
                .padding(.top, MarginTokens.Spacing.lg)
                .padding(.bottom, isBackRevealed ? MarginTokens.Spacing.md : MarginTokens.Spacing.lg)
                .frame(maxWidth: .infinity, minHeight: minFrontBodyHeight, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !isBackRevealed && effectiveQuestionMode != .cloze {
                        revealFullBackWithFlip()
                    }
                }
            }

            if isBackRevealed {
                cardBackBodyView(
                    card: card,
                    linkedNode: linkedNode,
                    linkedDoc: linkedDoc,
                    accentColor: accentBarColor,
                    showTopDivider: !suppressFrontHeading || hasAttachedImage,
                    suppressFrontDuplicate: !suppressFrontHeading
                )
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func cardGhostActionIcon<Content: View>(
        id: String,
        isActive: Bool = false,
        activeTint: Color? = nil,
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let resolvedActiveTint = activeTint ?? brandTint
        let fg: Color = isActive ? resolvedActiveTint : palette.secondaryText.color

        return Button(action: action) {
            content()
                .foregroundStyle(fg)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: .ghost(palette: palette, isActive: isActive, activeTint: resolvedActiveTint),
            cornerRadius: MarginTokens.Radius.control,
            pressedScale: 0.94
        ))
        .help(help)
    }

    func reviewContentDivider() -> some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(height: MarginTokens.Stroke.hairline)
    }

    private func normalizedHeadingComparisonKey(_ raw: String) -> String {
        var s = ProgressiveClozeEngine.parse(raw).plainText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("…") || s.hasSuffix("...") {
            if s.hasSuffix("…") {
                s.removeLast()
            } else if s.hasSuffix("...") {
                s.removeLast(3)
            }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    private func isHeadingPrefixOrDuplicate(_ heading: String, of body: String) -> Bool {
        let normHeading = normalizedHeadingComparisonKey(heading)
        let normBody = normalizedHeadingComparisonKey(body)
        guard !normHeading.isEmpty, !normBody.isEmpty else { return false }
        return normBody == normHeading || normBody.hasPrefix(normHeading)
    }

    private func resolvedFrontPromptText(for card: Flashcard) -> String {
        let rawPrompt: String = {
            switch effectiveQuestionMode {
            case .titleToContent:
                if !card.frontTitle.isEmpty {
                    let trimmedTitle = card.frontTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isTruncatedTitle = trimmedTitle.hasSuffix("...") || trimmedTitle.hasSuffix("…")
                    if isTruncatedTitle, !card.frontPrompt.isEmpty, card.frontPrompt.count > trimmedTitle.count {
                        return card.frontPrompt
                    }
                    return card.frontTitle
                }
                return card.frontPrompt
            case .excerptToComment, .frontBack, .cloze:
                return !card.frontPrompt.isEmpty ? card.frontPrompt : card.frontTitle
            }
        }()
        return completeMidWordTruncatedTitle(rawPrompt, against: card.backContent)
    }

    private func completeMidWordTruncatedTitle(_ rawTitle: String, against rawBody: String) -> String {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("…") || trimmed.hasSuffix("...") else { return rawTitle }

        var prefix = trimmed
        while prefix.hasSuffix("…") || prefix.hasSuffix("...") {
            if prefix.hasSuffix("…") {
                prefix.removeLast()
            } else if prefix.hasSuffix("...") {
                prefix.removeLast(3)
            }
            prefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !prefix.isEmpty else { return rawTitle }

        let body = ProgressiveClozeEngine.parse(rawBody).plainText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count > prefix.count,
              let range = body.range(of: prefix, options: [.anchored, .caseInsensitive]) else {
            return rawTitle
        }

        var end = range.upperBound
        while end < body.endIndex {
            let ch = body[end]
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "'" || ch == "’" {
                end = body.index(after: end)
            } else {
                break
            }
        }
        let completed = String(body[body.startIndex..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !completed.isEmpty else { return rawTitle }
        let remaining = body[end...].trimmingCharacters(in: .whitespacesAndNewlines)
        return remaining.isEmpty ? completed : "\(completed)…"
    }

    private func shouldSuppressFrontHeadingOnBack(card: Flashcard, showingBack: Bool) -> Bool {
        guard showingBack, effectiveQuestionMode != .cloze else { return false }
        let prompt = resolvedFrontPromptText(for: card)
        let cleanBack = ProgressiveClozeEngine.parse(card.backContent).plainText
        guard isHeadingPrefixOrDuplicate(prompt, of: cleanBack) else { return false }
        return normalizedHeadingComparisonKey(cleanBack).count > normalizedHeadingComparisonKey(prompt).count
    }

    private func isMaskedOrPlainHeadingDuplicate(_ heading: String, of parsed: ParsedProgressiveCloze) -> Bool {
        if isHeadingPrefixOrDuplicate(heading, of: parsed.plainText) {
            return true
        }
        let maskedBody = ProgressiveClozeEngine.maskedPlainPreview(parsed.rawMarkup)
        return isHeadingPrefixOrDuplicate(heading, of: maskedBody)
    }

    private func resolvedClozeCardHeading(for card: Flashcard, parsed: ParsedProgressiveCloze, showingBack: Bool) -> String {
        guard !card.frontTitle.isEmpty else { return "" }
        guard showingBack else { return card.frontTitle }
        if card.frontTitle.contains("{{") {
            return ProgressiveClozeEngine.parse(card.frontTitle).plainText
        }
        if card.frontTitle.contains("[…]") || card.frontTitle.contains("[...]") {
            if let nid = card.sourceNodeID,
               let node = reviewNodes(for: card).first(where: { $0.id == nid }),
               !node.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return ProgressiveClozeEngine.parse(node.title).plainText
            }
            return parsed.plainText.components(separatedBy: .newlines).first ?? parsed.plainText
        }
        return card.frontTitle
    }

    @ViewBuilder
    private func cardFrontBodyView(card: Flashcard, swatch: MarginHighlightSwatch, showingBack: Bool) -> some View {
        if effectiveQuestionMode == .cloze, let parsed = activeParsedCloze {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                if !card.frontTitle.isEmpty && !isMaskedOrPlainHeadingDuplicate(card.frontTitle, of: parsed) {
                    let displayTitle = resolvedClozeCardHeading(for: card, parsed: parsed, showingBack: showingBack)
                    richCardTextOrMath(displayTitle, fontSize: 17, isBold: false, colorIndex: card.colorIndex)
                }

                if parsed.orderedGroupIndices.count > 1 && clozeRevealMode == .hideOneRevealAll {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        ForEach(parsed.orderedGroupIndices, id: \.self) { gIdx in
                            let active = (activeSingleClozeGroup == gIdx)
                            Button {
                                withAnimation(reviewAnimation(MarginTokens.Motion.snappySpring)) {
                                    activeSingleClozeGroup = gIdx
                                    revealedClozeTokenIDs.removeAll()
                                }
                            } label: {
                                Text("填空 \(gIdx)")
                                    .font(MarginTokens.Typography.microNumeric)
                                    .foregroundStyle(active ? brandTint : palette.secondaryText.color)
                                    .padding(.horizontal, MarginTokens.Spacing.sm)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule()
                                            .fill(active ? palette.selectionFill.color : palette.subtleSurface.color)
                                    )
                            }
                            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.capsule, pressedScale: 0.96))
                        }
                    }
                }

                let segments = ProgressiveClozeEngine.buildSegments(
                    from: parsed,
                    mode: clozeRevealMode,
                    activeTargetGroup: activeSingleClozeGroup,
                    revealedTokenIDs: revealedClozeTokenIDs,
                    revealAll: showingBack
                )
                let segmentLines = ProgressiveClozeEngine.splitSegmentsIntoLines(segments)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(segmentLines.enumerated()), id: \.offset) { _, lineSegments in
                        if lineSegments.isEmpty {
                            Spacer().frame(height: 6)
                        } else {
                            ClozeWrappingFlowLayout(horizontalSpacing: 0, verticalSpacing: 8) {
                                ForEach(lineSegments) { seg in
                                    clozeSegmentView(seg, swatch: swatch)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            let promptText = resolvedFrontPromptText(for: card)
            richCardTextOrMath(
                promptText,
                fontSize: 18,
                isBold: true,
                colorIndex: card.colorIndex
            )
            .padding(.top, 8)
            .padding(.horizontal, 6)
        }
    }

    @ViewBuilder
    func richCardTextOrMath(_ raw: String, fontSize: CGFloat, isBold: Bool, colorIndex: Int) -> some View {
        if NativeMathInlineTokenizer.containsMathDelimiters(raw) || raw.contains("\\frac") || raw.contains("\\sum") || raw.contains("\\int") {
            let normalizedMath = raw.contains("$") ? raw : "$\(raw)$"
            MixedMathMarkdownView(
                source: normalizedMath,
                palette: palette,
                fontSize: fontSize,
                accentColorIndex: colorIndex
            )
        } else {
            let beautified = OfflineFormulaTextFormatter.beautify(raw)
            if (beautified.contains("**") || beautified.contains("`") || beautified.contains("*")),
               let attributed = try? AttributedString(
                   markdown: beautified,
                   options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
               ) {
                Text(attributed)
                    .font(.system(size: fontSize, weight: isBold ? .medium : .regular))
                    .lineSpacing(4.5)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(palette.primaryText.color)
                    .textSelection(.enabled)
            } else {
                Text(beautified)
                    .font(.system(size: fontSize, weight: isBold ? .medium : .regular))
                    .lineSpacing(4.5)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(palette.primaryText.color)
                    .textSelection(.enabled)
            }
        }
    }

    private func clozeStyledWordPieces(from rawText: String) -> [AttributedString] {
        let beautified = OfflineFormulaTextFormatter.beautify(rawText)
        let parsed: AttributedString
        if (beautified.contains("**") || beautified.contains("`") || beautified.contains("*")),
           let md = try? AttributedString(
               markdown: beautified,
               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
           ) {
            parsed = md
        } else {
            parsed = AttributedString(beautified)
        }
        let plain = String(parsed.characters)
        let chunks = splitWordsPreservingPunctuation(plain)
        var pieces: [AttributedString] = []
        pieces.reserveCapacity(chunks.count)
        var cursor = parsed.startIndex
        for chunk in chunks {
            let count = chunk.count
            guard count > 0 else { continue }
            let end = parsed.characters.index(cursor, offsetBy: count, limitedBy: parsed.endIndex) ?? parsed.endIndex
            pieces.append(AttributedString(parsed[cursor..<end]))
            cursor = end
        }
        return pieces
    }

    @ViewBuilder
    private func clozeSegmentView(_ seg: ProgressiveClozeSegment, swatch: MarginHighlightSwatch) -> some View {
        switch seg {
        case .text(_, let rawText):
            if NativeMathInlineTokenizer.containsMathDelimiters(rawText) {
                MixedMathMarkdownView(
                    source: rawText,
                    palette: palette,
                    fontSize: 15.5,
                    accentColorIndex: swatch.index
                )
            } else {
                ForEach(Array(clozeStyledWordPieces(from: rawText).enumerated()), id: \.offset) { _, piece in
                    Text(piece)
                        .font(MarginTokens.Typography.reviewQuestion)
                        .foregroundStyle(palette.primaryText.color)
                }
            }
        case .blank(_, let tokenID, let groupIndex, let answer, let hint, let isRevealed, let isNextFocus):
            clozeBlankButton(
                tokenID: tokenID,
                groupIndex: groupIndex,
                answer: answer,
                hint: hint,
                isRevealed: isRevealed,
                isNextFocus: isNextFocus,
                swatch: swatch
            )
            .padding(.horizontal, 2)
        }
    }

    private func clozeBlankButton(
        tokenID: Int,
        groupIndex: Int,
        answer: String,
        hint: String?,
        isRevealed: Bool,
        isNextFocus: Bool,
        swatch: MarginHighlightSwatch
    ) -> some View {
        let isHovered = (hoveredClozeTokenID == tokenID)
        let isLightNeutralSwatch = (swatch.index == 12 || swatch.index == 13)
        let strokeRGBA = isLightNeutralSwatch ? palette.accent : swatch.borderStroke(isDark: palette.isDark)
        let maskFillColor = isLightNeutralSwatch
            ? palette.selectionFill.color
            : swatch.clozeMaskFill(isDark: palette.isDark).color
        let revealedFillColor = isLightNeutralSwatch
            ? palette.selectionFill.color
            : swatch.headerFill(isDark: palette.isDark).withOpacity(palette.isDark ? 0.65 : 0.72).color

        return Button {
            toggleClozeTokenReveal(
                tokenID: tokenID,
                groupIndex: groupIndex,
                answer: answer,
                currentlyRevealed: isRevealed,
                directSingleTap: true
            )
        } label: {
            if isRevealed {
                Text(OfflineFormulaTextFormatter.beautify(answer))
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(revealedFillColor)
                    )
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(strokeRGBA.withOpacity(palette.isDark ? 0.88 : 0.82).color)
                            .frame(height: 1.6)
                    }
            } else {
                let maskText: String = {
                    if let hint, !hint.isEmpty {
                        return "[  ••• · \(hint)  ]"
                    }
                    return "[  •••  ]"
                }()
                Text(maskText)
                    .font(.system(size: 14.0, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(maskFillColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .stroke(
                                strokeRGBA.withOpacity((isHovered || isNextFocus) ? 0.92 : 0.62).color,
                                lineWidth: (isHovered || isNextFocus) ? MarginTokens.Stroke.card : MarginTokens.Stroke.subtle
                            )
                    )
                    .scaleEffect((isHovered && !reduceMotion) ? 1.03 : 1.0)
            }
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
        .onHover { inside in
            withAnimation(reviewAnimation(MarginTokens.Motion.microHover)) {
                hoveredClozeTokenID = inside ? tokenID : (hoveredClozeTokenID == tokenID ? nil : hoveredClozeTokenID)
            }
        }
        .help(isRevealed ? "点击重新遮挡此挖空" : "点击揭晓此挖空答案")
    }

    private func cardAttachedImageView(nsImg: NSImage, accentColor: Color) -> some View {
        let shouldMaskImage = !isBackRevealed && !isImageMaskRevealed && effectiveQuestionMode != .excerptToComment
        let _ = accentColor

        return ZStack {
            Image(nsImage: nsImg)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 230)
                .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                .blur(radius: shouldMaskImage ? 14 : 0)

            if shouldMaskImage {
                Button {
                    withAnimation(reviewAnimation(MarginTokens.Motion.quickFade)) {
                        isImageMaskRevealed = true
                    }
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.excerptRecallMask, size: 13, lineWidth: 1.38)
                        Text("点击显示图片摘录")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(palette.primaryText.color)
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                    .padding(.vertical, MarginTokens.Spacing.sm)
                    .background(
                        Capsule()
                            .fill(palette.floatingBarBackground.color)
                    )
                    .overlay(
                        Capsule()
                            .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
                    .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.capsule, pressedScale: 0.97))
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 3C. Card Back: Answer, Math and Notes

    private func cardBackBodyView(
        card: Flashcard,
        linkedNode: MindMapNode?,
        linkedDoc: MarginDocument?,
        accentColor: Color,
        showTopDivider: Bool = true,
        suppressFrontDuplicate: Bool = true
    ) -> some View {
        let cleanBack = ProgressiveClozeEngine.parse(card.backContent).plainText
        let displayedPromptParagraphs: Set<String> = {
            guard isBackRevealed, effectiveQuestionMode == .cloze else { return [] }
            // A shared delimiter or equation row is not a repeated paragraph.
            // Keep math-bearing answers on their existing rendering path.
            guard !NativeMathInlineTokenizer.containsMathDelimiters(cleanBack),
                  !cleanBack.contains("\\frac"),
                  !cleanBack.contains("\\sum"),
                  !cleanBack.contains("\\int"),
                  !cleanBack.contains("\\begin{"),
                  !cleanBack.contains("\\end{") else { return [] }

            // The list prompt may contain masks; compare against the revealed
            // text that is already visible above the answer on this card.
            let revealedPrompt = activeParsedCloze?.plainText
                ?? ProgressiveClozeEngine.parse(card.frontPrompt).plainText
            return Set(
                revealedPrompt
                    .components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        }()
        let nodeCommentSet: Set<String> = {
            guard let node = linkedNode else { return [] }
            return Set(node.comments.map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        }()
        let normalizedFrontKey = suppressFrontDuplicate
            ? normalizedHeadingComparisonKey(resolvedFrontPromptText(for: card))
            : ""
        let dedupedParagraphs: [String] = cleanBack
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { para in
                guard !para.isEmpty else { return false }
                if nodeCommentSet.contains(para) { return false }
                if displayedPromptParagraphs.contains(para) { return false }
                if !normalizedFrontKey.isEmpty, normalizedHeadingComparisonKey(para) == normalizedFrontKey {
                    return false
                }
                return true
            }
        let dedupedBack = dedupedParagraphs.joined(separator: "\n\n")
        let shouldShowBackText = !dedupedBack.isEmpty

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            if showTopDivider {
                reviewContentDivider()
            }

            if shouldShowBackText {
                richCardTextOrMath(
                    dedupedBack,
                    fontSize: showTopDivider ? 14.5 : 16.5,
                    isBold: !showTopDivider,
                    colorIndex: card.colorIndex
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, showTopDivider ? 0 : MarginTokens.Spacing.md)
            }

            if let node = linkedNode, !node.comments.isEmpty {
                if shouldShowBackText {
                    reviewContentDivider()
                }
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                    ForEach(Array(node.comments.enumerated()), id: \.element.id) { idx, comment in
                        if idx > 0 {
                            reviewContentDivider()
                        }
                        Group {
                            if comment.kind == .latex {
                                NativeMathView(
                                    latex: comment.content,
                                    fontSize: 14.0,
                                    textRGBA: palette.primaryText,
                                    displayMode: false
                                )
                            } else {
                                richCardTextOrMath(comment.content, fontSize: 13.5, isBold: false, colorIndex: card.colorIndex)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        .padding(.vertical, 1)
                    }
                }
            }

            reviewSessionComments(for: card)

            // Quiet Footer: Plain Hashtag Text + Subtle Inline Comment Trigger
            HStack(spacing: MarginTokens.Spacing.sm) {
                if !card.tags.isEmpty {
                    Text(card.tags.map { tag in tag.hasPrefix("#") ? tag : "#\(tag)" }.joined(separator: "  "))
                        .font(MarginTokens.Typography.cardMeta)
                        .foregroundStyle(palette.accent.color)
                        .lineLimit(1)
                } else if let doc = linkedDoc {
                    let pg = Self.normalizedPageIndex(card.pageIndex, pageCount: doc.pageCount) + 1
                    Text("\(doc.title) · p.\(pg)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                        .lineLimit(1)
                }

                Spacer()

                if !isAddingInlineReviewComment {
                    Button {
                        withAnimation(reviewAnimation(MarginTokens.Motion.quickFade)) {
                            isAddingInlineReviewComment = true
                        }
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            MarginMN4Icon(.excerptCommentBubble, size: 12.5, lineWidth: 1.48)
                            Text("批注")
                                .font(MarginTokens.Typography.caption)
                        }
                        .foregroundStyle(palette.mutedText.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))
                }
            }

            if isAddingInlineReviewComment {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    TextField("在这里添加复习过程的批注.", text: $inlineReviewCommentDraft)
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .padding(.vertical, MarginTokens.Spacing.xs)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.subtleSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .stroke(brandTint.opacity(0.45), lineWidth: MarginTokens.Stroke.hairline)
                        )
                        .onSubmit {
                            saveInlineReviewComment(for: card)
                        }

                    Button {
                        saveInlineReviewComment(for: card)
                    } label: {
                        Text("保存")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(onAccentText)
                            .padding(.horizontal, MarginTokens.Spacing.md)
                            .padding(.vertical, MarginTokens.Spacing.xs)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                    Button {
                        withAnimation(reviewAnimation(MarginTokens.Motion.quickFade)) {
                            isAddingInlineReviewComment = false
                            inlineReviewCommentDraft = ""
                        }
                    } label: {
                        MarginMN4Icon(.closeCross, size: 12, lineWidth: 1.48)
                            .foregroundStyle(palette.mutedText.color)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                }
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.xxl)
        .padding(.bottom, MarginTokens.Spacing.lg)
    }

    // MARK: - 3D. Four Equal Review Rating Controls

    @ViewBuilder
    private func bottomFourGradeRatingBar(card: Flashcard) -> some View {
        if isBackRevealed {
            HStack(spacing: MarginTokens.Review.cardStageVerticalPadding) {
                ForEach(scheduler.previewAllRatings(for: card)) { item in
                    let interval = activeTab == .cramAllStage ? "" : item.formattedInterval
                    let ratingKey = ratingControlKey(item.rating)
                    let titleText = ratingChineseTitle(item.rating)
                    let buttonTitle = interval.isEmpty ? titleText : "\(titleText) \(interval)"
                    Button {
                        gradeCurrentCard(card: card, rating: item.rating)
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xs) {
                            Text("\(item.rating.rawValue)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(MN4ReviewRatingVisualTokens.foreground)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                        .fill(MN4ReviewRatingVisualTokens.keycapFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                        .strokeBorder(MN4ReviewRatingVisualTokens.keycapBorder, lineWidth: MarginTokens.Stroke.hairline)
                                )
                            Text(titleText)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(MN4ReviewRatingVisualTokens.foreground)
                                .lineLimit(1)
                            if !interval.isEmpty {
                                Text(interval)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(MN4ReviewRatingVisualTokens.subtitleForeground)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                        }
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .frame(maxWidth: .infinity)
                        .frame(height: MarginTokens.Review.actionBarHeight)
                    }
                    .buttonStyle(MN4ReviewRatingButtonStyle(rating: item.rating, isDark: palette.isDark))
                    .help("\(titleText) · 下次复习：\(item.formattedInterval)（\(item.rating.rawValue)）")
                    .accessibilityIdentifier("review.rate.\(ratingKey)")
                    .mn4LiveTestableControl(id: "review.rate.\(ratingKey)", label: buttonTitle) {
                        gradeCurrentCard(card: card, rating: item.rating)
                    }
                }
            }
        }
    }

    private func ratingControlKey(_ rating: ReviewRating) -> String {
        switch rating {
        case .again: return "again"
        case .hard:  return "hard"
        case .good:  return "good"
        case .easy:  return "easy"
        }
    }

    private func ratingChineseTitle(_ rating: ReviewRating) -> String {
        switch rating {
        case .again: return "重来"
        case .hard:  return "困难"
        case .good:  return "良好"
        case .easy:  return "简单"
        }
    }

    private var queueCompletedHeroView: some View {
        let total = filteredCards.count
        let incorrectCount = filteredCards.filter { sessionIncorrectCardIDs.contains($0.id) }.count
        let hasFilters = selectedModeFilter != nil || selectedColorFilter != nil
            || selectedTagFilter != nil || filterStarredOnly || !searchQuery.isEmpty
        let hasDeckCards = allScopedCards.contains { selectedDeckName == nil || $0.deckName == selectedDeckName }
        let filteredEmpty = total == 0 && hasFilters && hasDeckCards
        let completionTitle = filteredEmpty
            ? "没有符合筛选的卡片"
            : (total == 0
                ? "复习卡片组是空的"
                : (activeTab == .cramAllStage
                    ? (isStudyingIncorrectOnly ? "错题演练已完成" : "本轮演练已完成")
                    : "今日待复习卡片已完成"))
        let completionMessage = filteredEmpty
            ? "清除筛选，即可继续查看此卡片组。"
            : (total == 0
                ? "从学习集中的脑图或摘录添加卡片，即可开始复习。"
                : "可以再次演练全部卡片，或复习本轮需要巩固的卡片。")

        return VStack(spacing: MarginTokens.Spacing.lg) {
            MarginMN4Icon(total == 0 ? .libraryReview : .checkmark, size: 32, lineWidth: 1.38)
                .foregroundStyle(palette.mutedText.withOpacity(0.55).color)

            Text(completionTitle)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.primaryText.color)

            Text(completionMessage)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.mutedText.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if sessionReviewedCount > 0 {
                HStack(spacing: MarginTokens.Spacing.md) {
                    completionStatBadge(label: "本轮复习", value: "\(sessionReviewedCount) 张")
                    completionStatBadge(label: "待巩固", value: "\(incorrectCount) 张")
                    completionStatBadge(label: "保留率", value: String(format: "%.0f%%", analyticsReport.averageRetrievability * 100.0))
                }
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                Button {
                    if isIndependentReviewWorkspace {
                        finishIndependentReview()
                    } else {
                        isStudyingIncorrectOnly = false
                        activeTab = .deckHome
                    }
                } label: {
                    Text("返回卡片组")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .secondary(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                if filteredEmpty {
                    Button {
                        selectedModeFilter = nil
                        selectedColorFilter = nil
                        selectedTagFilter = nil
                        filterStarredOnly = false
                        searchQuery = ""
                        syncCurrentCardSelection()
                    } label: {
                        Text("清除筛选")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.accent.color)
                            .padding(.horizontal, MarginTokens.Spacing.md)
                            .frame(height: 28)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                } else if total > 0 {
                    if incorrectCount > 0 {
                        Button {
                            cramCompletedIDs.removeAll()
                            isStudyingIncorrectOnly = true
                            activeTab = .cramAllStage
                            syncCurrentCardSelection()
                        } label: {
                            Text("复习错题 (\(incorrectCount))")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.statusDanger.color)
                                .padding(.horizontal, MarginTokens.Spacing.lg)
                                .frame(height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .fill(palette.statusDanger.withOpacity(0.10).color)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .stroke(palette.statusDanger.withOpacity(0.32).color, lineWidth: MarginTokens.Stroke.hairline)
                                )
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                    }

                    Button {
                        cramCompletedIDs.removeAll()
                        isStudyingIncorrectOnly = false
                        activeTab = .cramAllStage
                        syncCurrentCardSelection()
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            MarginMN4Icon(.refresh, size: 11.5, lineWidth: 1.38)
                            Text("全卡演练 (\(total))")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(onAccentText)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                } else {
                    Button {
                        prepareGeneratePopoverDefaults(preferredDeck: selectedDeckName)
                        isGeneratePopoverPresented = true
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            MarginMN4Icon(.plus, size: 11.5, lineWidth: 1.38)
                            Text("添加卡片到复习")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(onAccentText)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                }
            }
        }
        .padding(MarginTokens.Spacing.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


/// Exposes the actual SwiftUI card rectangle to the native offscreen collector.
/// It neither draws nor participates in pointer/key event handling.
private struct ReviewFlashcardNativeBoundsMarker: NSViewRepresentable {
    let isReady: Bool

    private var regionIdentifier: String {
        isReady ? "review.flashcardCard" : "review.flashcardCard.loading"
    }

    func makeNSView(context: Context) -> NSView {
        let view = PassiveBoundsView(frame: .zero)
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel("复习卡片")
        updateIdentifier(on: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        updateIdentifier(on: nsView)
    }

    private func updateIdentifier(on view: NSView) {
        // This reports the completion of the real async resource request, not a
        // guessed delay. The background keeps the actual card layout bounds.
        view.identifier = NSUserInterfaceItemIdentifier(regionIdentifier)
        view.setAccessibilityIdentifier(regionIdentifier)
    }

    private final class PassiveBoundsView: NSView {
        override var isOpaque: Bool { false }
        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
