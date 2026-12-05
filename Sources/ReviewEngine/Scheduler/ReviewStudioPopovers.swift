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
    // MARK: - 6. Bespoke MarginNote 4 Popovers & Sheets (10pt Panel / 12pt Modal)

    var generateDeckPopover: some View {
        let targetSS = activeUntrashedStudySets.first(where: { $0.id == genTargetStudySetID }) ?? store.activeStudySet ?? activeUntrashedStudySets.first
        let branchCandidates: [MindMapNode] = targetSS.map { ss in
            store.database.listNodes(studySetID: ss.id).filter { $0.parentID == nil || !$0.title.isEmpty }
        } ?? []

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MN4ReviewVectorGlyph(kind: .addReviewCard, size: 14, lineWidth: 1.38)
                    .foregroundStyle(brandTint)
                Text("添加卡片到复习卡片组")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                Text("来源学习集")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)
                MN4CustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 220,
                    items: {
                        activeUntrashedStudySets.map { ss in
                            MN4PopoverMenuItem(
                                id: ss.id,
                                title: ss.title,
                                iconKind: .libraryStudySets,
                                isSelected: genTargetStudySetID == ss.id
                            ) {
                                genTargetStudySetID = ss.id
                                if genDeckName.isEmpty { genDeckName = ss.title }
                                genBranchNodeID = ""
                            }
                        }
                    }
                ) {
                    mnDropdownFieldLabel(text: targetSS?.title ?? "请先创建学习集")
                }
            }

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                Text("目标复习卡片组名称")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)
                mnTextField("输入新复习卡片组名称或复用现有卡组", text: $genDeckName)
            }

            if !branchCandidates.isEmpty {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                    Text("限定脑图分支（可选）")
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.mutedText.color)
                    MN4CustomPopoverButton(
                        palette: palette,
                        arrowEdge: .bottom,
                        minWidth: 220,
                        sections: {
                            let allSection = MN4PopoverMenuSection(id: "all", items: [
                                MN4PopoverMenuItem(
                                    id: "all-nodes",
                                    title: "整套学习集全部节点与摘录",
                                    isSelected: genBranchNodeID.isEmpty
                                ) { genBranchNodeID = "" }
                            ])
                            let branchItems = branchCandidates.prefix(30).map { n in
                                MN4PopoverMenuItem(
                                    id: n.id,
                                    title: n.title.isEmpty ? String(n.bodyText.prefix(24)) : n.title,
                                    isSelected: genBranchNodeID == n.id
                                ) { genBranchNodeID = n.id }
                            }
                            return [allSection, MN4PopoverMenuSection(id: "branches", items: branchItems)]
                        }
                    ) {
                        let selectedTitle = branchCandidates.first(where: { $0.id == genBranchNodeID })?.title
                        mnDropdownFieldLabel(text: genBranchNodeID.isEmpty ? "整套学习集全部节点与摘录" : (selectedTitle ?? "指定分支"))
                    }
                }
            }

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                Text("普通卡片制卡模板")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.mutedText.color)
                MN4CustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 200,
                    items: {
                        FlashcardQuestionMode.allCases.map { m in
                            MN4PopoverMenuItem(
                                id: m.rawValue,
                                title: m.displayTitle,
                                isSelected: genPreferredMode == m
                            ) { genPreferredMode = m }
                        }
                    }
                ) {
                    mnDropdownFieldLabel(text: genPreferredMode.displayTitle)
                }
            }

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                mnCheckboxRow(title: "仅导入含挖空或重点标记的卡片", isOn: $genOnlyClozeOrEmphasis)
                mnCheckboxRow(title: "多组挖空自动拆分为独立子卡片", isOn: $genSplitMultiCloze)
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                Spacer()
                Button {
                    isGeneratePopoverPresented = false
                } label: {
                    Text("取消")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                Button {
                    guard let ss = targetSS else { return }
                    let opts = DeckGenerationOptions(
                        studySetID: ss.id,
                        deckName: genDeckName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ss.title : genDeckName,
                        rootBranchNodeID: genBranchNodeID.isEmpty ? nil : genBranchNodeID,
                        includeNodes: true,
                        includeUnlinkedExcerpts: genBranchNodeID.isEmpty,
                        preferredModeForPlainCards: genPreferredMode,
                        splitMultiClozeIntoSeparateCards: genSplitMultiCloze,
                        filterColorIndices: genColorFilter,
                        onlyEmphasisOrCloze: genOnlyClozeOrEmphasis
                    )
                    if let summary = try? FlashcardDeckGenerator.generateDeck(options: opts, in: store.database) {
                        store.reloadAll()
                        selectedDeckName = summary.deckName
                        isGeneratePopoverPresented = false
                        syncCurrentCardSelection()
                        store.showToast("\(summary.createdCount + summary.updatedCount) 张卡片加入复习卡片组「\(summary.deckName)」")
                    }
                } label: {
                    Text("添加到复习卡片组")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(onAccentText)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                .disabled(targetSS == nil)
            }
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(width: 388)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
    }

    var newCardPopover: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.excerptCreateCard, size: 14, lineWidth: 1.38)
                    .foregroundStyle(brandTint)
                Text("新建复习卡片")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
            }

            mnTextField("所属复习卡片组名称", text: $newCardDeckName)

            HStack(spacing: 2) {
                ForEach([FlashcardQuestionMode.cloze, .frontBack, .titleToContent], id: \.self) { m in
                    let active = (newCardMode == m)
                    Button {
                        withAnimation(reviewAnimation(MarginTokens.Motion.segmentEase)) {
                            newCardMode = m
                        }
                    } label: {
                        Text(shortQuestionModeTitle(m))
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? palette.primaryText.color : palette.secondaryText.color)
                            .padding(.horizontal, MarginTokens.Spacing.md)
                            .frame(height: 22)
                            .background {
                                if active {
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                        .fill(palette.segmentedActiveThumb.color)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                                .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                                        )
                                }
                            }
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: active ? .custom : .ghost(palette: palette), cornerRadius: MarginTokens.Radius.segmentedThumb, pressedScale: 0.97))
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                    .fill(palette.segmentedTrack.color)
            )

            mnTextField("卡片正面（问题或概念标题）", text: $newCardTitle)

            if newCardMode == .cloze {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    mnTextField("输入要挖空的关键词自动包裹", text: $newCardClozeWord)
                    Button {
                        guard !newCardClozeWord.isEmpty else { return }
                        let base = newCardCloze.isEmpty ? newCardBack : newCardCloze
                        newCardCloze = ProgressiveClozeEngine.wrapSubstringAsCloze(in: base, substring: newCardClozeWord)
                        newCardClozeWord = ""
                    } label: {
                        HStack(spacing: 3) {
                            MarginMN4Icon(.excerptClozeBracket, size: 11.5, lineWidth: 1.38)
                            Text("挖空")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(brandTint)
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                }

                mnMultilineEditor(text: $newCardCloze, height: 64, placeholder: "例如：FSRS 幂律遗忘曲线为 {{c1::R(t,S) = (1 + 19/81 * t/S)^(-0.5)}}")
            } else {
                mnMultilineEditor(text: $newCardPrompt, height: 52, placeholder: "正面提问正文（可选，留空使用标题）")
            }

            mnMultilineEditor(text: $newCardBack, height: 68, placeholder: "输入背面完整答案、公式推导或批注…")

            colorSwatchPickerRow(selection: $newCardColorIndex)

            HStack {
                Spacer()
                Button {
                    isNewCardPopoverPresented = false
                } label: {
                    Text("取消")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                Button {
                    createManualFlashcard()
                } label: {
                    Text("创建卡片")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(onAccentText)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
            }
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(width: 404)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
    }

    func editCardPopover(card: Flashcard) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.renamePencil, size: 13.5, lineWidth: 1.38)
                    .foregroundStyle(brandTint)
                Text("编辑卡片")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                mnTextField("复习卡片组", text: $editDeckName)
                MN4CustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 164,
                    items: {
                        FlashcardQuestionMode.allCases.map { m in
                            MN4PopoverMenuItem(
                                id: m.rawValue,
                                title: m.displayTitle,
                                isSelected: editMode == m
                            ) { editMode = m }
                        }
                    }
                ) {
                    mnDropdownFieldLabel(text: shortQuestionModeTitle(editMode))
                        .frame(width: 112)
                }
            }

            mnTextField("正面标题（问题）", text: $editTitle)

            if editMode == .cloze {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    mnTextField("输入要设为挖空的词语", text: $editClozeTargetWord)
                    Button {
                        guard !editClozeTargetWord.isEmpty else { return }
                        let base = editCloze.isEmpty ? editBack : editCloze
                        editCloze = ProgressiveClozeEngine.wrapSubstringAsCloze(in: base, substring: editClozeTargetWord)
                        editMode = .cloze
                        editClozeTargetWord = ""
                    } label: {
                        HStack(spacing: 3) {
                            MarginMN4Icon(.excerptClozeBracket, size: 11.5, lineWidth: 1.38)
                            Text("设为填空")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(brandTint)
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.96))
                }
                mnMultilineEditor(text: $editCloze, height: 62, placeholder: "挖空语法：{{c1::答案::提示}}")
            } else {
                mnTextField("正面提问正文", text: $editPrompt)
            }

            mnMultilineEditor(text: $editBack, height: 70, placeholder: "背面完整答案与解析…")
            mnTextField("#标签（以空格分隔）", text: $editTagsText)
            colorSwatchPickerRow(selection: $editColorIndex)

            HStack {
                Button(role: .destructive) {
                    do {
                        try store.database.deleteFlashcard(id: card.id)
                        discardReviewUndo(for: [card.id])
                        starredCardIDs.remove(card.id)
                        persistStarredCards()
                        cramCompletedIDs.remove(card.id)
                        sessionIncorrectCardIDs.remove(card.id)
                        store.reloadAll()
                        isEditPopoverPresented = false
                        syncCurrentCardSelection()
                        store.showToast("已从复习卡片组移除，原笔记保留")
                    } catch {
                        store.showToast("移除复习卡片失败：\(error.localizedDescription)")
                    }
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xxs) {
                        MarginMN4Icon(.libraryTrash, size: 12, lineWidth: 1.38)
                        Text("删除")
                            .font(MarginTokens.Typography.subbarTitle)
                    }
                    .foregroundStyle(palette.statusDanger.color)
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                Spacer()

                Button {
                    isEditPopoverPresented = false
                } label: {
                    Text("取消")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                Button {
                    saveEditedFlashcardAndSyncOrigin(card: card)
                } label: {
                    Text("保存")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(onAccentText)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
            }
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(width: 416)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
    }

    /// Front questions are independent from source notes. A back edit is written
    /// through only when its previous value identifies one source field exactly.
    private func saveEditedFlashcardAndSyncOrigin(card: Flashcard) {
        func normalizedQuestionText(_ value: String) -> String {
            value.replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func normalizedSourceText(_ value: String) -> String {
            normalizedQuestionText(ProgressiveClozeEngine.parse(value).plainText)
        }

        var updated = card
        let cleanDeck = editDeckName.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.deckName = cleanDeck.isEmpty ? card.deckName : cleanDeck
        updated.questionMode = editMode
        updated.frontTitle = editTitle
        updated.frontPrompt = editPrompt.isEmpty ? editTitle : editPrompt
        updated.backContent = editBack
        updated.clozeMarkup = ProgressiveClozeEngine.normalizeMarkup(editMode == .cloze ? editCloze : "")
        updated.colorIndex = editColorIndex
        updated.tags = editTagsText
            .split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "#" })
            .map(String.init)

        let parsedCloze = ProgressiveClozeEngine.parse(updated.clozeMarkup)
        if editMode == .cloze && parsedCloze.hasCloze {
            updated.frontPrompt = ProgressiveClozeEngine.maskedPlainPreview(updated.clozeMarkup)
        }

        let questionBodyChanged: Bool
        if editMode == .cloze {
            questionBodyChanged = normalizedQuestionText(updated.clozeMarkup)
                != normalizedQuestionText(ProgressiveClozeEngine.normalizeMarkup(card.clozeMarkup))
        } else {
            questionBodyChanged = normalizedQuestionText(editPrompt)
                != normalizedQuestionText(card.frontPrompt)
        }
        if updated.questionMode != card.questionMode
            || normalizedQuestionText(editTitle) != normalizedQuestionText(card.frontTitle)
            || questionBodyChanged {
            updated.isQuestionManuallyEdited = true
        }

        let backChanged = updated.backContent != card.backContent
        let metadataChanged = updated.colorIndex != card.colorIndex || updated.tags != card.tags
        let syncSourceBack = backChanged && !FlashcardDeckGenerator.isSplitClozeCardID(updated.id)
        let previousBack = normalizedSourceText(card.backContent)
        var didSyncSourceBack = false
        do {
            try store.database.inTransaction {
                // A concurrent editor may already have protected this question.
                if store.database.getFlashcard(id: card.id)?.isQuestionManuallyEdited == true {
                    updated.isQuestionManuallyEdited = true
                }
                try store.database.upsertFlashcard(updated)
                var linkedExcerptIDFromNode: String?
                var mergedExcerptIDsFromNode: [String] = []
                var canSyncExcerptTextBack = updated.sourceNodeID == nil
                if let nid = updated.sourceNodeID, var node = store.database.getNode(id: nid) {
                    linkedExcerptIDFromNode = node.excerptID
                    mergedExcerptIDsFromNode = node.mergedExcerptIDs
                    if node.mergedExcerptIDs.isEmpty, node.comments.isEmpty,
                       let excerptID = updated.sourceExcerptID ?? node.excerptID,
                       node.excerptID == excerptID,
                       let sourceExcerpt = store.database.getExcerpt(id: excerptID) {
                        let sourceText = sourceExcerpt.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let excerptText = normalizedSourceText(
                            sourceText.isEmpty ? (sourceExcerpt.ocrText ?? "") : sourceExcerpt.text
                        )
                        let nodeText = normalizedSourceText(node.bodyText)
                        canSyncExcerptTextBack = (nodeText.isEmpty || nodeText == excerptText)
                            && previousBack == excerptText
                    }
                    var didSyncNodeBack = false
                    if syncSourceBack {
                        if card.questionMode == .excerptToComment, node.comments.count == 1,
                           node.comments[0].kind != .image, node.comments[0].kind != .drawing,
                           previousBack == normalizedSourceText(node.comments[0].content) {
                            // Preserve the comment's identity, kind, assets and creation time.
                            node.comments[0].content = updated.backContent
                            didSyncNodeBack = true
                        } else if node.comments.isEmpty, node.mergedExcerptIDs.isEmpty,
                                  previousBack == normalizedSourceText(node.bodyText)
                                    || canSyncExcerptTextBack {
                            // Do not flatten combined excerpts/comments into the node body.
                            node.bodyText = updated.backContent
                            didSyncNodeBack = true
                        }
                    }
                    if didSyncNodeBack || metadataChanged {
                        node.colorIndex = updated.colorIndex
                        node.tags = updated.tags
                        node.updatedAt = Date()
                        try store.database.upsertNode(node)
                    }
                    didSyncSourceBack = didSyncSourceBack || didSyncNodeBack
                }

                let primaryExcerptID = updated.sourceExcerptID ?? linkedExcerptIDFromNode
                if let eid = primaryExcerptID,
                   var excerpt = store.database.getExcerpt(id: eid) {
                    let syncExcerptComment = syncSourceBack && updated.sourceNodeID == nil
                        && card.questionMode == .excerptToComment
                        && previousBack == normalizedSourceText(excerpt.commentText ?? "")
                    let sourceText = excerpt.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let excerptText = normalizedSourceText(
                        sourceText.isEmpty ? (excerpt.ocrText ?? "") : excerpt.text
                    )
                    let syncExcerptText = syncSourceBack && canSyncExcerptTextBack
                        && card.questionMode != .excerptToComment && previousBack == excerptText
                    if syncExcerptComment || syncExcerptText || metadataChanged {
                        if syncExcerptComment {
                            excerpt.commentText = updated.backContent
                            didSyncSourceBack = true
                        } else if syncExcerptText {
                            excerpt.text = updated.backContent
                            didSyncSourceBack = true
                            // Old ranges no longer describe edited text. Front cloze edits
                            // must never create or replace source-document ranges.
                            excerpt.clozeSpans = []
                        }
                        excerpt.colorIndex = updated.colorIndex
                        excerpt.tags = updated.tags
                        excerpt.updatedAt = Date()
                        try store.database.upsertExcerpt(excerpt)
                    }
                }
                if metadataChanged, !mergedExcerptIDsFromNode.isEmpty {
                    let now = Date()
                    for mergedID in mergedExcerptIDsFromNode where mergedID != primaryExcerptID {
                        guard var mergedExcerpt = store.database.getExcerpt(id: mergedID) else { continue }
                        mergedExcerpt.colorIndex = updated.colorIndex
                        mergedExcerpt.tags = updated.tags
                        mergedExcerpt.updatedAt = now
                        try store.database.upsertExcerpt(mergedExcerpt)
                    }
                }
            }
            discardReviewUndo(for: [card.id])
            store.reloadAll()
            isEditPopoverPresented = false
            loadSourceCropPreview()
            if didSyncSourceBack {
                store.showToast("已保存卡片并同步背面内容到原笔记")
            } else if backChanged && (card.sourceNodeID != nil || card.sourceExcerptID != nil) {
                store.showToast("已保存复习卡片；背面仅用于复习，原笔记结构保留")
            } else {
                store.showToast("已保存复习卡片")
            }
        } catch {
            store.showToast("保存复习卡片失败：\(error.localizedDescription)")
        }
    }

    var renameDeckSheet: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            Text("重命名复习卡片组")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)

            mnTextField("请输入新的复习卡片组名称", text: $renameDeckDraft)

            HStack {
                Spacer()
                Button {
                    renameDeckSourceName = nil
                } label: {
                    Text("取消")
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))

                Button {
                    let trimmed = renameDeckDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    if let oldName = renameDeckSourceName,
                       renameDeck(from: oldName, to: trimmed) {
                        renameDeckSourceName = nil
                    }
                } label: {
                    Text("确定")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(onAccentText)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                .disabled(renameDeckDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(width: 356)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
    }

    // MARK: - Bespoke MN4 Control Primitives

    private func mnTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(MarginTokens.Typography.cardBody)
            .foregroundStyle(palette.primaryText.color)
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(palette.subtleSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            )
    }

    private func mnDropdownFieldLabel(text: String) -> some View {
        HStack {
            Text(text)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(1)
            Spacer()
            MarginMN4Icon(.chevronDown, size: 10, lineWidth: 1.38)
                .foregroundStyle(palette.mutedText.color)
        }
        .padding(.horizontal, MarginTokens.Spacing.md)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(palette.subtleSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
        )
    }

    private func mnMultilineEditor(text: Binding<String>, height: CGFloat, placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: text)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .scrollContentBackground(.hidden)
                .padding(MarginTokens.Spacing.xs)
                .frame(height: height)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(palette.subtleSurface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                )

            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
                    .padding(.horizontal, MarginTokens.Spacing.md)
                    .padding(.vertical, MarginTokens.Spacing.sm)
                    .allowsHitTesting(false)
            }
        }
    }

    private func mnCheckboxRow(title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(isOn.wrappedValue ? .selectionCircleOn : .selectionCircleOff, size: 13.5, lineWidth: 1.50)
                    .foregroundStyle(isOn.wrappedValue ? palette.accent.color : palette.mutedText.color)
                Text(title)
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.985))
    }

    private func colorSwatchPickerRow(selection: Binding<Int>) -> some View {
        ReviewColorSwatchGrid(selection: selection, palette: palette)
    }


    // Shared by the live toolbar popover and the offscreen inspection surface.
    var reviewSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            mnSubbarPopoverSectionHeader("挖空遮挡揭晓方式")
            ForEach(ClozeRevealMode.allCases) { rm in
                mnSubbarPopoverItem(title: rm.displayTitle, selected: clozeRevealMode == rm) {
                    resetCardRevealState()
                    clozeRevealMode = rm
                    isSettingsPopoverPresented = false
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, MarginTokens.Spacing.xxs)

            mnSubbarPopoverSectionHeader("队列排序方式")
            ForEach(ReviewQueueSortOrder.allCases) { order in
                mnSubbarPopoverItem(title: order.title, selected: sortOrder == order) {
                    if order == .randomShuffle { shuffleSeed &+= 1 }
                    sortOrder = order
                    syncCurrentCardSelection()
                    isSettingsPopoverPresented = false
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, MarginTokens.Spacing.xxs)

            mnSubbarPopoverSectionHeader("记忆调度算法")
            ForEach(ReviewAlgorithm.allCases, id: \.self) { algo in
                mnSubbarPopoverItem(title: algo.displayTitle, selected: store.reviewAlgorithm == algo) {
                    store.reviewAlgorithm = algo
                }
            }
            HStack(spacing: MarginTokens.Spacing.xxs) {
                Text("保留率")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
                Spacer()
                ForEach([0.85, 0.90, 0.93, 0.95], id: \.self) { r in
                    let pct = Int((r * 100).rounded())
                    let selected = abs(desiredRetention - r) < 0.005
                    Button {
                        retentionChangeGeneration &+= 1
                        desiredRetention = r
                        var s = FSRSv5Scheduler.load(from: store.database)
                        s.fsrsParameters.desiredRetention = r
                        s.saveSettings(to: store.database)
                    } label: {
                        Text("\(pct)%")
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(selected ? brandTint : palette.secondaryText.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(selected ? palette.selectionFill.color : palette.subtleSurface.color)
                            )
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.95))
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .padding(.vertical, MarginTokens.Spacing.xxs)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, MarginTokens.Spacing.xxs)

            mnSubbarPopoverItem(
                title: activeTab == .cramAllStage ? "切回正常到期队列" : "进入全卡强化演练",
                selected: activeTab == .cramAllStage
            ) {
                cramCompletedIDs.removeAll()
                isStudyingIncorrectOnly = false
                activeTab = (activeTab == .cramAllStage) ? .dueStage : .cramAllStage
                syncCurrentCardSelection()
                isSettingsPopoverPresented = false
            }
            mnSubbarPopoverItem(title: isRefreshingReviewQuestions ? "正在更新卡片问题…" : "更新卡片问题", selected: false) {
                isSettingsPopoverPresented = false
                refreshExistingReviewQuestions()
            }
            .disabled(filteredCards.isEmpty)
            mnSubbarPopoverItem(title: "手动新建复习卡片…", selected: false) {
                isSettingsPopoverPresented = false
                prepareNewCardDefaults(preferredDeck: selectedDeckName)
                isNewCardPopoverPresented = true
            }
            mnSubbarPopoverItem(title: "导出 Anki 卡包 (.apkg)…", selected: false) {
                isSettingsPopoverPresented = false
                isExportSheetPresented = true
            }
            if isEmbeddedInStudyWorkspace {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.vertical, MarginTokens.Spacing.xxs)
                mnSubbarPopoverItem(title: "退出复习返回分屏脑图", selected: false) {
                    isSettingsPopoverPresented = false
                    store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                }
            }
        }
        .padding(MarginTokens.Spacing.sm)
        .frame(width: 248)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    // The same configuration view is hosted by the live sheet and offscreen snapshots.
    var reviewExportConfiguration: some View {
        MarginExportSheetView(
            store: store,
            targetStudySetID: effectiveStudySetScopeID ?? currentCard?.studySetID ?? store.activeStudySet?.id,
            onDismiss: { isExportSheetPresented = false }
        )
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }
}
