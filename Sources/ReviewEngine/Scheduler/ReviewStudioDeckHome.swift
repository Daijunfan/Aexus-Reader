import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import PDFKit
import AexusCore
import ReaderEngine
import MindMapEngine

extension ReviewStudioView {
    // MARK: - 2. Review Card Decks Home (`deckHomeStage`)

    var deckHomeStage: some View {
        let report = analyticsReport
        let covers = deckCoverItems

        return ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: AexusTokens.Spacing.xl) {
                // Restrained Header + Search + Compact Streak Strip (Zero SaaS KPI Banner Clutter)
                HStack(alignment: .center, spacing: AexusTokens.Spacing.md) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: AexusTokens.Spacing.sm) {
                            Text("复习卡片组")
                                .font(AexusTokens.Typography.libraryHeaderTitle)
                                .foregroundStyle(palette.primaryText.color)

                            if report.dueNowCount > 0 {
                                Text("\(report.dueNowCount) 待复习")
                                    .font(AexusTokens.Typography.microNumeric)
                                    .foregroundStyle(palette.statusWarning.color)
                                    .padding(.horizontal, AexusTokens.Spacing.xs)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule()
                                            .fill(palette.statusWarning.withOpacity(0.12).color)
                                    )
                            }
                        }

                        Text("共 \(availableDeckNames.count) 个卡片组 · \(report.totalCards) 张卡片 · 今日已复习 \(report.reviewedTodayCount) 次")
                            .font(AexusTokens.Typography.shelfItemMeta)
                            .foregroundStyle(palette.mutedText.color)
                    }

                    Spacer()

                    // Search Card Decks
                    HStack(spacing: AexusTokens.Spacing.xs) {
                        ReaderIcon(.search, size: 12, lineWidth: 1.38)
                            .foregroundStyle(palette.mutedText.color)
                        TextField("搜索复习卡片组", text: $deckSearchQuery)
                            .textFieldStyle(.plain)
                            .font(AexusTokens.Typography.cardBody)
                            .foregroundStyle(palette.primaryText.color)
                        if !deckSearchQuery.isEmpty {
                            Button {
                                deckSearchQuery = ""
                            } label: {
                                ReaderIcon(.closeCross, size: 10, lineWidth: 1.38)
                                    .foregroundStyle(palette.mutedText.color)
                                    .frame(width: 18, height: 18)
                            }
                            .buttonStyle(ReaderReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: AexusTokens.Radius.micro, pressedScale: 0.94))
                        }
                    }
                    .padding(.horizontal, AexusTokens.Spacing.md)
                    .frame(width: 196, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(palette.subtleSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .stroke(palette.divider.color, lineWidth: AexusTokens.Stroke.hairline)
                    )

                    Button {
                        isExportSheetPresented = true
                    } label: {
                        HStack(spacing: AexusTokens.Spacing.xxs) {
                            ReaderIcon(.exportShare, size: 12, lineWidth: 1.38)
                            Text("导出")
                                .font(AexusTokens.Typography.subbarTitle)
                        }
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, AexusTokens.Spacing.md)
                        .frame(height: 26)
                    }
                    .buttonStyle(ReaderReviewTactileButtonStyle(surface: .secondary(palette: palette), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.97))

                    Button {
                        prepareGeneratePopoverDefaults(preferredDeck: nil)
                        isGeneratePopoverPresented = true
                    } label: {
                        HStack(spacing: AexusTokens.Spacing.xxs) {
                            ReaderIcon(.plus, size: 12, lineWidth: 1.45)
                            Text("添加卡片")
                                .font(AexusTokens.Typography.subbarTitle)
                        }
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, AexusTokens.Spacing.md)
                        .frame(height: 26)
                    }
                    .buttonStyle(ReaderReviewTactileButtonStyle(surface: .secondary(palette: palette), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.97))
                }

                // Card Deck Cover Grid OR Clean Native Empty State
                if covers.isEmpty {
                    emptyDeckShelfView
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 256, maximum: 316), spacing: AexusTokens.Spacing.xl)],
                        spacing: AexusTokens.Spacing.xl
                    ) {
                        ForEach(covers) { item in
                            deckCoverCardView(item)
                        }
                    }

                    let syncedSSIDs = Set(allScopedCards.map(\.studySetID))
                    let unsyncedSets = activeUntrashedStudySets.filter { !syncedSSIDs.contains($0.id) }
                    if !unsyncedSets.isEmpty && !scopeCurrentStudySetOnly {
                        quickSyncStudySetsStrip(unsyncedSets)
                    }
                }
            }
            .padding(AexusTokens.Spacing.xxl)
        }
        .background(palette.windowBackground.color)
    }

    private func deckCoverCardView(_ item: AexusDeckCoverItem) -> some View {
        let spineColor = item.isSmartAllDueDeck
            ? brandTint
            : AexusTokens.swatch(item.dominantColorIndex).cardHeader.color
        let total = max(1, item.totalCount)
        let masteredRatio = CGFloat(item.masteredCount) / CGFloat(total)

        return VStack(alignment: .leading, spacing: AexusTokens.Spacing.md) {
            HStack(alignment: .top, spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(.libraryReview, size: 17, lineWidth: 1.50)
                    .foregroundStyle(spineColor)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(spineColor.opacity(0.11))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.deckName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                    Text(item.studySetTitle)
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .lineLimit(1)
                }

                Spacer(minLength: AexusTokens.Spacing.xxs)
            }

            VStack(alignment: .leading, spacing: AexusTokens.Spacing.xxs) {
                if item.sampleQuestionTitles.isEmpty {
                    Text("包含 \(item.totalCount) 张复习卡片")
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .lineLimit(1)
                } else {
                    ForEach(Array(item.sampleQuestionTitles.enumerated()), id: \.offset) { _, sample in
                        Text(sample)
                            .font(AexusTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .lineLimit(1)
                    }
                }
            }
            .frame(minHeight: 30, alignment: .topLeading)

            HStack(spacing: 6) {
                if item.dueCount > 0 {
                    Circle()
                        .fill(palette.statusWarning.color)
                        .frame(width: 5.5, height: 5.5)
                    Text("\(item.dueCount) 待复习")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.statusWarning.color)
                    Text("· 共 \(item.totalCount) 张")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                } else {
                    Text("0 待复习 · 共 \(item.totalCount) 张")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                }
                Spacer()
                let _ = masteredRatio
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            HStack(spacing: AexusTokens.Spacing.xs) {
                Button {
                    activateReviewDeck(item, tab: item.dueCount > 0 ? .dueStage : .cramAllStage)
                } label: {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        ReaderIcon(.play, size: 11, lineWidth: 1.48)
                        Text(item.dueCount > 0 ? "开始复习" : "全卡演练")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(item.dueCount > 0 ? brandTint : palette.primaryText.color)
                    .padding(.horizontal, AexusTokens.Spacing.md)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(item.dueCount > 0 ? palette.selectionFill.color : palette.subtleSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .stroke(item.dueCount > 0 ? brandTint.opacity(0.35) : palette.divider.color, lineWidth: AexusTokens.Stroke.hairline)
                    )
                }
                .buttonStyle(ReaderReviewTactileButtonStyle(surface: .custom, cornerRadius: AexusTokens.Radius.control, pressedScale: 0.97))

                Button {
                    activateReviewDeck(item, tab: .cardBrowser)
                } label: {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        ReaderIcon(.listView, size: 12, lineWidth: 1.45)
                        Text("浏览")
                            .font(AexusTokens.Typography.caption)
                    }
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(.horizontal, AexusTokens.Spacing.sm)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(palette.subtleSurface.color)
                    )
                }
                .buttonStyle(ReaderReviewTactileButtonStyle(surface: .custom, cornerRadius: AexusTokens.Radius.control, pressedScale: 0.97))

                Spacer(minLength: 0)

                if !item.isSmartAllDueDeck {
                    Button {
                        prepareGeneratePopoverDefaults(preferredDeck: item.deckName, preferredStudySetID: item.studySetID)
                        isGeneratePopoverPresented = true
                    } label: {
                        ReaderIcon(.plus, size: 13.5, lineWidth: 1.48)
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(ReaderReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.94))
                    .help("从学习集或脑图分支追加卡片到此卡片组")
                }
            }
        }
        .padding(.leading, AexusTokens.Spacing.lg + 3)
        .padding(.trailing, AexusTokens.Spacing.lg)
        .padding(.vertical, AexusTokens.Spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.panel, style: .continuous)
                .fill(palette.cardBackground.color)
        )
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(
                topLeadingRadius: AexusTokens.Radius.panel,
                bottomLeadingRadius: AexusTokens.Radius.panel,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
            .fill(spineColor.opacity(0.85))
            .frame(width: 3.5)
        }
        .overlay(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.panel, style: .continuous)
                .stroke(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.hairline)
        )
        .readerShadow(AexusTokens.Elevation.card(isDark: palette.isDark))
        .contentShape(Rectangle())
        .reviewPointingHand(true)
        .onTapGesture {
            guard NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty else { return }
            activateReviewDeck(item)
        }
        .contextMenu {
            Button {
                activateReviewDeck(item)
            } label: {
                Text("开始复习")
            }

            Button {
                activateReviewDeck(item, tab: .cramAllStage)
            } label: {
                Text("全卡演练（不计调度）")
            }

            Button {
                activateReviewDeck(item, tab: .cardBrowser)
            } label: {
                Text("浏览卡片列表")
            }

            if !item.isSmartAllDueDeck {
                Divider()

                Button {
                    prepareGeneratePopoverDefaults(preferredDeck: item.deckName, preferredStudySetID: item.studySetID)
                    isGeneratePopoverPresented = true
                } label: {
                    Text("从脑图分支同步卡片…")
                }

                Button {
                    renameDeckSourceName = item.deckName
                    renameDeckDraft = item.deckName
                } label: {
                    Text("重命名复习卡片组…")
                }

                Button {
                    isExportSheetPresented = true
                } label: {
                    Text("导出 Anki 卡包 (.apkg)…")
                }

                Button {
                    resetDeckProgress(deckName: item.deckName)
                } label: {
                    Text("重置全部卡片为今日到期")
                }

                Divider()

                Button(role: .destructive) {
                    deleteDeck(deckName: item.deckName)
                } label: {
                    Text("删除复习卡片组")
                }
            }
        }
    }

    private var emptyDeckShelfView: some View {
        VStack(spacing: AexusTokens.Spacing.xl) {
            VStack(spacing: AexusTokens.Spacing.md) {
                ReaderIcon(.libraryReview, size: 34, lineWidth: 1.38)
                    .foregroundStyle(palette.mutedText.withOpacity(0.55).color)

                Text("复习卡片组是空的")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.primaryText.color)

                Text("从学习集脑图或摘录添加卡片，按间隔记忆节奏开始复习")
                    .font(AexusTokens.Typography.cardBody)
                    .foregroundStyle(palette.mutedText.color)
                    .multilineTextAlignment(.center)

                HStack(spacing: AexusTokens.Spacing.sm) {
                    Button {
                        prepareGeneratePopoverDefaults(preferredDeck: nil)
                        isGeneratePopoverPresented = true
                    } label: {
                        HStack(spacing: AexusTokens.Spacing.xxs) {
                            ReaderIcon(.plus, size: 11.5, lineWidth: 1.38)
                            Text("添加卡片到复习")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(onAccentText)
                        .padding(.horizontal, AexusTokens.Spacing.lg)
                        .frame(height: 28)
                    }
                    .buttonStyle(ReaderReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.97))

                    Button {
                        prepareNewCardDefaults(preferredDeck: nil)
                        isNewCardPopoverPresented = true
                    } label: {
                        Text("手动新建卡片")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(palette.primaryText.color)
                            .padding(.horizontal, AexusTokens.Spacing.lg)
                            .frame(height: 28)
                    }
                    .buttonStyle(ReaderReviewTactileButtonStyle(surface: .secondary(palette: palette), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.97))
                }
                .padding(.top, AexusTokens.Spacing.xxs)
            }
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity)

            if !activeUntrashedStudySets.isEmpty {
                quickSyncStudySetsStrip(activeUntrashedStudySets)
            }
        }
    }

    private func quickSyncStudySetsStrip(_ sets: [StudySet]) -> some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.md) {
            Text("从现有学习集添加卡片组")
                .font(AexusTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 296), spacing: AexusTokens.Spacing.md)], spacing: AexusTokens.Spacing.md) {
                ForEach(sets.prefix(8)) { ss in
                    let nodeCnt = store.database.listNodes(studySetID: ss.id).count
                    let exCnt = store.database.listExcerpts(studySetID: ss.id).count
                    HStack(spacing: AexusTokens.Spacing.sm) {
                        ReaderIcon(.libraryStudySets, size: 14, lineWidth: 1.38)
                            .foregroundStyle(palette.secondaryText.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ss.title)
                                .font(AexusTokens.Typography.shelfItemTitle)
                                .foregroundStyle(palette.primaryText.color)
                                .lineLimit(1)
                            Text("\(nodeCnt) 卡片 · \(exCnt) 摘录")
                                .font(AexusTokens.Typography.shelfItemMeta)
                                .foregroundStyle(palette.mutedText.color)
                        }
                        Spacer(minLength: AexusTokens.Spacing.xxs)
                        Button {
                            quickGenerateDeck(for: ss)
                        } label: {
                            Text("添加")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(brandTint)
                                .padding(.horizontal, AexusTokens.Spacing.sm)
                                .padding(.vertical, AexusTokens.Spacing.xxs)
                                .background(
                                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                        .fill(palette.selectionFill.color)
                                )
                        }
                        .buttonStyle(ReaderReviewTactileButtonStyle(surface: .custom, cornerRadius: AexusTokens.Radius.control, pressedScale: 0.96))
                    }
                    .padding(.horizontal, AexusTokens.Spacing.lg)
                    .padding(.vertical, AexusTokens.Spacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.panel, style: .continuous)
                            .fill(palette.cardBackground.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.panel, style: .continuous)
                            .stroke(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.hairline)
                    )
                }
            }
        }
    }

}
