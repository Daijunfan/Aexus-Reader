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
    // MARK: - 1. Unified 34pt MarginNote 4 Review Subbar (Zero Double-Topbar Clutter)

    var isReviewSessionActive: Bool {
        activeTab == .dueStage || activeTab == .cramAllStage
    }

    var isCharcoalSessionToolbar: Bool {
        isReviewSessionActive && !isIndependentReviewWorkspace
    }

    var reviewTopToolbar: some View {
        Group {
            if isReviewSessionActive {
                reviewSessionToolbar
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: MarginTokens.Spacing.lg) {
                        subbarLeftCluster
                        Spacer(minLength: MarginTokens.Spacing.sm)
                        subbarCenterSegmentedSwitcher
                        Spacer(minLength: MarginTokens.Spacing.sm)
                        subbarRightCluster
                    }
                    .frame(height: MarginTokens.mindMapSubToolbarHeight)

                    VStack(spacing: 0) {
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            subbarLeftCluster
                            Spacer(minLength: MarginTokens.Spacing.sm)
                            subbarRightCluster
                        }
                        .frame(height: MarginTokens.mindMapSubToolbarHeight)
                        subbarCenterSegmentedSwitcher
                            .frame(maxWidth: .infinity)
                            .frame(height: MarginTokens.mindMapSubToolbarHeight)
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .background(palette.mindMapSubbarBackground.color)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(palette.divider.color)
                        .frame(height: MarginTokens.Stroke.hairline)
                }
            }
        }
    }

    private var reviewSessionToolbar: some View {
        ZStack {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Button {
                    isLeftSidebarOpen = false
                    isRightContextOpen = false
                    isStudyingIncorrectOnly = false
                    activeTab = .deckHome
                } label: {
                    Text("完成")
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .frame(height: 26)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .stageGhost(foreground: reviewStageForeground), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                .help("结束本轮复习，返回卡片组")

                Button {
                    withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                        isLeftSidebarOpen.toggle()
                        if isLeftSidebarOpen { isRightContextOpen = false }
                    }
                } label: {
                    MarginMN4Icon(.listView, size: 17)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .stageGhost(foreground: reviewStageForeground, isActive: isLeftSidebarOpen), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                .help("展开或收起复习队列")
                .accessibilityLabel("复习队列")
                .mn4LiveTestableControl(id: "review.toolbar.queue", label: "复习队列") {
                    withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                        isLeftSidebarOpen.toggle()
                        if isLeftSidebarOpen { isRightContextOpen = false }
                    }
                }

                if !undoStack.isEmpty {
                    Button {
                        performUndoLastReview()
                    } label: {
                        MN4ReviewVectorGlyph(kind: .undoArc, size: 17, lineWidth: 1.5)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .stageGhost(foreground: reviewStageForeground), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                    .help("撤销上一次评分 (⌘Z)")
                }

                Spacer(minLength: 0)

                reviewSpeechControls

                reviewSortMenu
                reviewFilterMenu

                Button {
                    toggleReviewCardFace()
                } label: {
                    MN4ReviewVectorGlyph(kind: .flipCard, size: 16.5, lineWidth: 1.5)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .stageGhost(foreground: reviewStageForeground, isActive: isBackRevealed), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                .disabled(currentCard == nil)
                .accessibilityLabel(isBackRevealed ? "正面" : "翻转")
                .help(isBackRevealed ? "翻回正面 (Space)" : "显示答案 (Space)")
                .mn4LiveTestableControl(id: "review.toolbar.flip", label: "翻转") {
                    guard currentCard != nil else { return }
                    toggleReviewCardFace()
                }

                subbarDeckSettingsMenu
            }

            Text(selectedDeckName ?? currentCard?.deckName ?? "复习")
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 152)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
        }
        .foregroundStyle(reviewStageForeground)
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .frame(height: MarginTokens.mindMapSubToolbarHeight)
        .background(reviewToolbarFill)
        .popover(isPresented: $isGeneratePopoverPresented, arrowEdge: .bottom) {
            generateDeckPopover
                .presentationBackground(palette.cardElevatedBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .popover(isPresented: $isNewCardPopoverPresented, arrowEdge: .bottom) {
            newCardPopover
                .presentationBackground(palette.cardElevatedBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    private var subbarLeftCluster: some View {
        let queue = activeQueueCards
        let remaining = queue.count
        let currentIdx = (queue.firstIndex(where: { $0.id == currentCard?.id }) ?? 0) + 1

        return HStack(spacing: MarginTokens.Spacing.sm) {
            if activeTab == .dueStage || activeTab == .cramAllStage {
                subbarIconButton(
                    id: "subbar.queue",
                    isActive: isLeftSidebarOpen,
                    help: "展开或收起复习队列侧栏"
                ) {
                    withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                        isLeftSidebarOpen.toggle()
                    }
                } content: {
                    MN4ReviewVectorGlyph(kind: .reviewQueue, size: 17.0, lineWidth: 1.60)
                }
            }

            subbarDeckSelectorMenu

            if activeTab == .dueStage || activeTab == .cramAllStage {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Text(remaining > 0 ? "\(min(currentIdx, remaining)) / \(remaining)" : "0 / 0")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(remaining > 0 ? palette.secondaryText.color : palette.mutedText.color)
                        .padding(.leading, 2)

                    if remaining > 1 {
                        HStack(spacing: 1) {
                            Button {
                                stepQueueCard(delta: -1)
                            } label: {
                                MarginMN4Icon(.chevronLeft, size: 13.5, lineWidth: 1.56)
                                    .foregroundStyle(palette.secondaryText.color)
                                    .frame(width: 22, height: 24)
                            }
                            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))
                            .help("上一张卡片 ([ 或 ←)")

                            Button {
                                stepQueueCard(delta: 1)
                            } label: {
                                MarginMN4Icon(.chevronRight, size: 13.5, lineWidth: 1.56)
                                    .foregroundStyle(palette.secondaryText.color)
                                    .frame(width: 22, height: 24)
                            }
                            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))
                            .help("下一张卡片 (] 或 →)")
                        }
                    }
                }

                if activeTab == .cramAllStage {
                    Button {
                        isStudyingIncorrectOnly = false
                        activeTab = .dueStage
                        syncCurrentCardSelection()
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            Text(isStudyingIncorrectOnly ? "错题演练" : "全卡演练")
                                .font(MarginTokens.Typography.microNumeric)
                            MarginMN4Icon(.closeCross, size: 9, lineWidth: 1.45)
                        }
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .frame(height: 21)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.subtleSurface.color)
                        )
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                    .help("退出强化演练并返回待复习队列")
                }
            }

            if let branchID = selectedBranchRootNodeID,
               let node = store.nodes.first(where: { $0.id == branchID }) {
                HStack(spacing: MarginTokens.Spacing.xxs) {
                    MarginMN4Icon(.mindMapTree, size: 12, lineWidth: 1.45)
                    Text(node.title.isEmpty ? "选中分支" : node.title)
                        .font(MarginTokens.Typography.caption)
                        .lineLimit(1)
                        .frame(maxWidth: 110)
                    Button {
                        selectedBranchRootNodeID = nil
                        syncCurrentCardSelection()
                    } label: {
                        MarginMN4Icon(.closeCross, size: 9.5, lineWidth: 1.45)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))
                }
                .foregroundStyle(palette.primaryText.color)
                .padding(.horizontal, MarginTokens.Spacing.xs)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(palette.subtleSurface.color)
                )
            }
        }
    }

    private var subbarDeckSelectorMenu: some View {
        let deckTitle = selectedDeckName
            ?? store.activeStudySet?.title
            ?? "全部卡片组"
        let isHovered = (hoveredToolbarKey == "subbar.deckSelector")

        return Button {
            isDeckSelectorPopoverPresented.toggle()
        } label: {
            HStack(spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.libraryReview, size: 16.5, lineWidth: 1.58)
                    .foregroundStyle(palette.secondaryText.color)
                Text(deckTitle)
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                    .frame(maxWidth: 168, alignment: .leading)
                MarginMN4Icon(.chevronDown, size: 11.5, lineWidth: 1.55)
                    .foregroundStyle(palette.mutedText.color)
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isHovered ? palette.hoverFill.color : palette.subtleSurface.withOpacity(0.75).color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            )
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
        .onHover { inside in
            hoveredToolbarKey = inside ? "subbar.deckSelector" : (hoveredToolbarKey == "subbar.deckSelector" ? nil : hoveredToolbarKey)
        }
        .popover(isPresented: $isDeckSelectorPopoverPresented, arrowEdge: .bottom) {
            reviewDeckSelectorPopover
        }
        .help("切换当前复习卡片组")
    }

    // Shared by the live popover and the mounted Review snapshot surface.
    var reviewDeckSelectorPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            mnSubbarPopoverItem(
                title: "全部复习卡片 (\(allScopedCards.count))",
                selected: selectedDeckName == nil
            ) {
                selectedDeckName = nil
                isDeckSelectorPopoverPresented = false
            }
            if !availableDeckNames.isEmpty {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.vertical, MarginTokens.Spacing.xxs)
                ForEach(availableDeckNames, id: \.self) { deck in
                    let cnt = allScopedCards.filter { $0.deckName == deck }.count
                    let dueCnt = allScopedCards.filter { $0.deckName == deck && $0.dueAt <= Date() }.count
                    mnSubbarPopoverItem(
                        title: "\(deck) (\(dueCnt) 待复习 / \(cnt))",
                        selected: selectedDeckName == deck
                    ) {
                        selectedDeckName = deck
                        isDeckSelectorPopoverPresented = false
                    }
                }
            }
            if !isIndependentReviewWorkspace, let ss = store.activeStudySet {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.vertical, MarginTokens.Spacing.xxs)
                mnSubbarPopoverItem(
                    title: scopeCurrentStudySetOnly ? "切换为跨学习集全部卡组" : "仅显示当前学习集「\(ss.title)」",
                    selected: false
                ) {
                    scopeCurrentStudySetOnly.toggle()
                    selectedDeckName = nil
                    syncCurrentCardSelection()
                    isDeckSelectorPopoverPresented = false
                }
            }
            if isEmbeddedInStudyWorkspace {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.vertical, MarginTokens.Spacing.xxs)
                mnSubbarPopoverItem(
                    title: "管理复习卡片组…",
                    selected: activeTab == .deckHome
                ) {
                    activeTab = .deckHome
                    isDeckSelectorPopoverPresented = false
                }
            }
        }
        .padding(MarginTokens.Spacing.sm)
        .frame(width: 248)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private var subbarCenterSegmentedSwitcher: some View {
        let tabs: [ReviewWorkbenchTab] = isEmbeddedInStudyWorkspace
            ? [.dueStage, .cardBrowser, .statsHeatmap]
            : [.deckHome, .dueStage, .cardBrowser, .statsHeatmap]
        let dueCount = dueQueueCards.count

        return HStack(spacing: 2) {
            ForEach(tabs) { tab in
                let isSelected: Bool = {
                    if tab == .dueStage {
                        return activeTab == .dueStage || activeTab == .cramAllStage || (isEmbeddedInStudyWorkspace && activeTab == .deckHome)
                    }
                    return activeTab == tab
                }()

                Button {
                    withAnimation(reviewAnimation(MarginTokens.Motion.segmentEase)) {
                        if tab == .dueStage {
                            isStudyingIncorrectOnly = false
                        }
                        activeTab = tab
                        syncCurrentCardSelection()
                    }
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xxs) {
                        Text(tab.title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? palette.primaryText.color : palette.secondaryText.color)
                            .lineLimit(1)

                        if tab == .dueStage && dueCount > 0 {
                            Text("\(dueCount)")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(isSelected ? palette.statusWarning.color : palette.mutedText.color)
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.md)
                    .frame(height: 21)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                .fill(palette.segmentedActiveThumb.color)
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                        .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                                )
                                .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
                        }
                    }
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: isSelected ? .custom : .ghost(palette: palette), cornerRadius: MarginTokens.Radius.segmentedThumb, pressedScale: 0.97))
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                .fill(palette.segmentedTrack.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    private var subbarRightCluster: some View {
        return HStack(spacing: MarginTokens.Spacing.xxs) {
            if !undoStack.isEmpty {
                subbarIconButton(
                    id: "subbar.undo",
                    isActive: false,
                    help: "撤销上一次评分 (⌘Z)"
                ) {
                    performUndoLastReview()
                } content: {
                    MN4ReviewVectorGlyph(kind: .undoArc, size: 17.0, lineWidth: 1.60)
                }
            }

            subbarIconButton(
                id: "subbar.add",
                isActive: isGeneratePopoverPresented,
                help: "从学习集或脑图分支添加卡片到复习"
            ) {
                prepareGeneratePopoverDefaults(preferredDeck: selectedDeckName)
                isGeneratePopoverPresented = true
            } content: {
                MN4ReviewVectorGlyph(kind: .addReviewCard, size: 17.0, lineWidth: 1.60)
            }
            .popover(isPresented: $isGeneratePopoverPresented, arrowEdge: .bottom) {
                generateDeckPopover
                    .presentationBackground(palette.cardElevatedBackground.color)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }

            subbarIconButton(
                id: "subbar.stats",
                isActive: isStatsPopoverPresented,
                help: "复习统计与记忆热力图速览"
            ) {
                isStatsPopoverPresented.toggle()
            } content: {
                MN4ReviewVectorGlyph(kind: .barChart, size: 17.0, lineWidth: 1.60)
            }
            .popover(isPresented: $isStatsPopoverPresented, arrowEdge: .bottom) {
                reviewStatsQuickPopover
                    .presentationBackground(palette.cardElevatedBackground.color)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }

            Button {
                store.reviewAlgorithm = (store.reviewAlgorithm == .fsrs) ? .sm2 : .fsrs
            } label: {
                Text(store.reviewAlgorithm == .fsrs ? "FSRS" : "SM-2")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(palette.subtleSurface.withOpacity(0.78).color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
            }
            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))
            .help("点击切换记忆调度算法（FSRS v5 ⇄ SM-2）")

            subbarDeckSettingsMenu
        }
        .popover(isPresented: $isNewCardPopoverPresented, arrowEdge: .bottom) {
            newCardPopover
                .presentationBackground(palette.cardElevatedBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    var reviewStatsQuickPopover: some View {
        let rep = analyticsReport
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                MN4ReviewVectorGlyph(kind: .barChart, size: 16.5, lineWidth: 1.58)
                    .foregroundStyle(brandTint)
                Text("复习统计与记忆热力图")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Text(String(format: "保留率 %.0f%%", rep.overallRetentionRate * 100.0))
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.statusSuccess.color)
                    .padding(.horizontal, MarginTokens.Spacing.xs)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(palette.statusSuccess.withOpacity(0.14).color)
                    )
            }

            HStack(spacing: MarginTokens.Spacing.xs) {
                quickPopoverMetricPill(title: "待复习", value: "\(rep.dueNowCount)", tint: rep.dueNowCount > 0 ? palette.statusWarning.color : brandTint)
                quickPopoverMetricPill(title: "今日已刷", value: "\(rep.reviewedTodayCount)", tint: brandTint)
                quickPopoverMetricPill(title: "连续天数", value: "\(rep.currentStreakDays)d", tint: palette.statusSuccess.color)
                quickPopoverMetricPill(title: "平均稳定", value: String(format: "%.1fd", rep.averageStabilityDays), tint: palette.statusInfo.color)
            }

            ReviewCompactStreakStripView(
                days: rep.heatmap365,
                palette: palette,
                currentStreak: rep.currentStreakDays,
                reviewedTodayCount: rep.reviewedTodayCount,
                onTapExpandStats: {
                    isStatsPopoverPresented = false
                    activeTab = .statsHeatmap
                }
            )

            Button {
                isStatsPopoverPresented = false
                activeTab = .statsHeatmap
            } label: {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Spacer()
                    Text("打开完整 365 天统计与遗忘曲线")
                        .font(.system(size: 12, weight: .semibold))
                    MarginMN4Icon(.chevronRight, size: 12, lineWidth: 1.55)
                    Spacer()
                }
                .foregroundStyle(brandTint)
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
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(width: 316)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
    }

    private func quickPopoverMetricPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(palette.mutedText.color)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.vertical, MarginTokens.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(palette.cardBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
    }

    private func subbarIconButton<Content: View>(
        id: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let fg: Color = isActive ? brandTint : palette.secondaryText.color

        return Button(action: action) {
            content()
                .foregroundStyle(fg)
                .frame(width: 28, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .stroke(isActive ? brandTint.opacity(0.32) : Color.clear, lineWidth: MarginTokens.Stroke.hairline)
                )
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: .ghost(palette: palette, isActive: isActive),
            cornerRadius: MarginTokens.Radius.control,
            pressedScale: 0.94
        ))
        .help(help)
    }

    private var subbarDeckSettingsMenu: some View {
        Button {
            isSettingsPopoverPresented.toggle()
        } label: {
            MarginMN4Icon(.ellipsis, size: 17)
                .foregroundStyle(isCharcoalSessionToolbar ? reviewStageForeground : (isSettingsPopoverPresented ? brandTint : palette.secondaryText.color))
                .frame(width: 28, height: 26)
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: isCharcoalSessionToolbar
                ? .stageGhost(foreground: reviewStageForeground, isActive: isSettingsPopoverPresented)
                : .ghost(palette: palette, isActive: isSettingsPopoverPresented),
            cornerRadius: MarginTokens.Radius.control,
            pressedScale: 0.94
        ))
        .popover(isPresented: $isSettingsPopoverPresented, arrowEdge: .bottom) {
            reviewSettingsPopover
        }
        .help("卡组与复习参数设置")
        .mn4LiveTestableControl(id: "review.toolbar.settings", label: "卡组与复习参数设置") {
            isSettingsPopoverPresented.toggle()
        }
    }

    func mnSubbarPopoverSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(MarginTokens.Typography.sectionHeader)
            .foregroundStyle(palette.mutedText.color)
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .padding(.top, 2)
            .padding(.bottom, 1)
    }

    func mnSubbarPopoverItem(
        title: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                if selected {
                    MarginMN4Icon(.checkmark, size: 10.5, lineWidth: 1.38)
                        .foregroundStyle(brandTint)
                        .frame(width: 12)
                } else {
                    Color.clear.frame(width: 12, height: 10)
                }
                Text(title)
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(selected ? brandTint : palette.primaryText.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MarginTokens.Spacing.xs)
            .frame(height: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(
            surface: .row(palette: palette, isSelected: selected),
            cornerRadius: MarginTokens.Radius.control,
            pressedScale: 0.985
        ))
    }

}
