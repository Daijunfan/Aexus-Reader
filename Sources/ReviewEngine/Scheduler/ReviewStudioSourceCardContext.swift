import Foundation
import SwiftUI
import AppKit
import MarginCore
import ReaderEngine
import MindMapEngine

extension ReviewStudioView {
    /// The original note stays available beside the review question, using the
    /// same asynchronous resource snapshot as the document and mind-map tabs.
    func rightSourceCardTab(card: Flashcard) -> some View {
        let nodes = reviewNodes(for: card)
        let excerpts = reviewExcerpts(for: card)
        let nodeByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let node = card.sourceNodeID.flatMap { nodeByID[$0] }
        let relatedExcerpts = sourceContextExcerpts(card: card, node: node, excerpts: excerpts)
        let children = node.map { parent in
            nodes.filter { $0.parentID == parent.id }.sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.id < $1.id
            }
        } ?? []
        let ancestors = node.map { buildAncestorChain(for: $0, nodeByID: nodeByID) } ?? []
        let siblingCount = node.map { active in
            nodes.filter { $0.parentID == active.parentID && $0.id != active.id }.count
        } ?? 0
        let resourcesReady = store.activeStudySet?.id == card.studySetID
            || reviewCardResources.cardID == card.id

        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                if !resourcesReady && (card.sourceNodeID != nil || card.sourceExcerptID != nil) {
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("正在读取原卡片")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72)
                } else {
                    if let node {
                        sourceContextNode(
                            node,
                            card: card,
                            isOriginal: true,
                            ancestors: ancestors,
                            childCount: children.count,
                            siblingCount: siblingCount
                        )
                    } else if relatedExcerpts.isEmpty {
                        sourceContextSavedCard(card)
                        if card.sourceNodeID != nil || card.sourceExcerptID != nil {
                            Text("原卡片已不可用，显示保存的复习卡片内容。")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                        }
                    }

                    if reviewCardResources.cardID == card.id,
                       let image = reviewCardResources.image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control))
                            .accessibilityLabel("原卡片图片")
                    }

                    ForEach(relatedExcerpts) { excerpt in
                        sourceContextExcerpt(excerpt, card: card, primaryNode: node)
                    }

                    if !children.isEmpty {
                        Text("子卡片 (\(children.count))")
                            .font(MarginTokens.Typography.sectionHeader)
                            .foregroundStyle(palette.secondaryText.color)
                        ForEach(children) { child in
                            sourceContextNode(child, card: card, isOriginal: false)
                        }
                    }
                }
                sourceContextReviewHistory(card)
            }
            .padding(MarginTokens.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.sidebarBackground.color)
        .accessibilityIdentifier("review.context.sourceCard")
    }

    private func sourceContextExcerpts(
        card: Flashcard,
        node: MindMapNode?,
        excerpts: [Excerpt]
    ) -> [Excerpt] {
        var ids: [String] = []
        if let id = card.sourceExcerptID { ids.append(id) }
        if let id = node?.excerptID { ids.append(id) }
        ids.append(contentsOf: node?.mergedExcerptIDs ?? [])
        let byID = excerpts.reduce(into: [String: Excerpt]()) { $0[$1.id] = $1 }
        var seen = Set<String>()
        return ids.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return byID[id]
        }
    }

    /// Normalizes plain text (stripping cloze wrappers and collapsing whitespace)
    /// to detect verbatim duplicates already displayed on the active review stage.
    private func normalizedSourceComparisonText(_ raw: String) -> String {
        let plain = ProgressiveClozeEngine.parse(raw).plainText
        return plain
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isTextAlreadyVisibleOnStage(_ candidate: String, card: Flashcard) -> Bool {
        let normalized = normalizedSourceComparisonText(candidate)
        guard !normalized.isEmpty else { return false }

        var visibleSources: [String] = [
            card.frontTitle,
            card.frontPrompt,
            card.clozeMarkup
        ]
        if isBackRevealed {
            visibleSources.append(card.backContent)
        }

        for source in visibleSources {
            let stageNorm = normalizedSourceComparisonText(source)
            guard !stageNorm.isEmpty else { continue }
            if stageNorm == normalized { return true }
            if normalized.count >= 12 && stageNorm.contains(normalized) { return true }
            if stageNorm.count >= 12 && normalized.contains(stageNorm) { return true }
        }
        return false
    }

    private func sourceContextNode(
        _ node: MindMapNode,
        card: Flashcard,
        isOriginal: Bool,
        ancestors: [MindMapNode] = [],
        childCount: Int = 0,
        siblingCount: Int = 0
    ) -> some View {
        let trimmedBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleNorm = normalizedSourceComparisonText(node.title)
        let bodyNorm = normalizedSourceComparisonText(trimmedBody)
        let showBody: Bool = {
            guard !trimmedBody.isEmpty else { return false }
            if !isOriginal { return true }
            if isTextAlreadyVisibleOnStage(trimmedBody, card: card) { return false }
            if !titleNorm.isEmpty && titleNorm == bodyNorm { return false }
            return true
        }()

        let distinctComments = node.comments.filter { comment in
            let text = comment.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return true }
            return !isOriginal || !isTextAlreadyVisibleOnStage(text, card: card)
        }

        let deckLabel = card.deckName.trimmingCharacters(in: .whitespacesAndNewlines)

        return sourceContextSurface {
            HStack(alignment: .firstTextBaseline, spacing: MarginTokens.Spacing.xs) {
                Circle()
                    .fill(MarginTokens.swatch(node.colorIndex).cardHeader.color)
                    .frame(width: 6, height: 6)
                Text(node.title.isEmpty ? "无标题卡片" : node.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(isOriginal ? 2 : 3)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if isOriginal {
                    Text("原卡片")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                }
            }

            if isOriginal {
                // Concise structural metadata (hierarchy path, deck, neighborhood counts)
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                    if !ancestors.isEmpty {
                        let path = ancestors
                            .map { $0.title.isEmpty ? "无标题节点" : $0.title }
                            .joined(separator: " › ")
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            MarginMN4Icon(.mindMapTree, size: 10.5, lineWidth: 1.38)
                                .foregroundStyle(palette.mutedText.color)
                            Text(path)
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.secondaryText.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    let metaParts: [String] = {
                        var parts: [String] = []
                        if !deckLabel.isEmpty { parts.append(deckLabel) }
                        if childCount > 0 { parts.append("子卡片 \(childCount)") }
                        if siblingCount > 0 { parts.append("同级 \(siblingCount)") }
                        return parts
                    }()
                    if !metaParts.isEmpty {
                        Text(metaParts.joined(separator: " · "))
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }

            if showBody {
                sourceContextText(trimmedBody, colorIndex: node.colorIndex)
            }
            sourceContextTags(node.tags)
            if !distinctComments.isEmpty {
                reviewContentDivider()
                Text("批注")
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.secondaryText.color)
                ForEach(distinctComments) { comment in
                    if !comment.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sourceContextText(comment.content, colorIndex: node.colorIndex)
                    } else {
                        Text(comment.kind.displayTitle)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                    }
                }
            }
            Button {
                var target = card
                target.sourceNodeID = node.id
                target.studySetID = node.studySetID
                jumpToOriginMindMapNode(for: target)
            } label: {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(.mindMapFocusTarget, size: 12, lineWidth: 1.38)
                    Text("在脑图中查看")
                        .font(MarginTokens.Typography.caption)
                    Spacer()
                }
                .foregroundStyle(brandTint)
                .padding(.vertical, 2)
            }
            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.98))
            .accessibilityIdentifier("review.context.sourceCard.node.\(node.id)")
        }
    }

    private func sourceContextExcerpt(_ excerpt: Excerpt, card: Flashcard, primaryNode: MindMapNode? = nil) -> some View {
        let document = store.documents.first { $0.id == excerpt.documentID && !$0.isTrashed }
        let rawText = excerpt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (excerpt.ocrText ?? "") : excerpt.text
        let excerptNorm = normalizedSourceComparisonText(rawText)
        let primaryNodeNorm = primaryNode.map { normalizedSourceComparisonText($0.bodyText) } ?? ""
        let isDuplicateText = !excerptNorm.isEmpty && (
            isTextAlreadyVisibleOnStage(rawText, card: card)
            || (!primaryNodeNorm.isEmpty && excerptNorm == primaryNodeNorm)
        )
        let distinctComment: String? = {
            guard let comment = excerpt.commentText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !comment.isEmpty,
                  !isTextAlreadyVisibleOnStage(comment, card: card) else { return nil }
            return comment
        }()

        return sourceContextSurface {
            HStack(spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.excerptJumpSource, size: 12, lineWidth: 1.38)
                    .foregroundStyle(MarginTokens.swatch(excerpt.colorIndex).cardHeader.color)
                Text(document?.title ?? "原文摘录")
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Text("P.\(max(0, excerpt.pageIndex) + 1)")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
            }

            if !rawText.isEmpty && !isDuplicateText {
                sourceContextText(rawText, colorIndex: excerpt.colorIndex)
            } else if document != nil {
                Text("原文摘录位于第 \(max(0, excerpt.pageIndex) + 1) 页，可在文档对照中查看上下文。")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let distinctComment {
                reviewContentDivider()
                sourceContextText(distinctComment, colorIndex: excerpt.colorIndex)
            }
            sourceContextTags(excerpt.tags)

            if document != nil {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Button {
                        withAnimation(reviewAnimation(MarginTokens.Motion.segmentEase)) {
                            rightDrawerTab = .originalBookPDF
                            loadSourceCropPreview(preferSynchronous: true)
                        }
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            MarginMN4Icon(.libraryDocuments, size: 11, lineWidth: 1.38)
                            Text("原文对照")
                                .font(MarginTokens.Typography.caption)
                        }
                        .foregroundStyle(brandTint)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.97))

                    Button {
                        var target = card
                        // An excerpt can be one of several merged sources. Do not
                        // let its parent node redirect this jump to another source.
                        target.sourceNodeID = nil
                        target.sourceExcerptID = excerpt.id
                        target.studySetID = excerpt.studySetID
                        target.documentID = excerpt.documentID
                        target.pageIndex = excerpt.pageIndex
                        target.highlightRect = excerpt.rects.first
                        jumpToOriginPDF(for: target)
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            Text("查看原文")
                                .font(MarginTokens.Typography.caption)
                            MarginMN4Icon(.excerptJumpSource, size: 11, lineWidth: 1.38)
                        }
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.97))
                    .accessibilityIdentifier("review.context.sourceCard.excerpt.\(excerpt.id)")

                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func sourceContextSavedCard(_ card: Flashcard) -> some View {
        sourceContextSurface {
            Text(card.frontTitle.isEmpty ? "复习卡片" : card.frontTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.primaryText.color)
                .textSelection(.enabled)
            if !card.frontPrompt.isEmpty && card.frontPrompt != card.frontTitle {
                sourceContextText(card.frontPrompt, colorIndex: card.colorIndex)
            }
            if !card.backContent.isEmpty {
                reviewContentDivider()
                sourceContextText(card.backContent, colorIndex: card.colorIndex)
            }
            sourceContextTags(card.tags)
            if let documentID = card.documentID,
               store.documents.contains(where: { $0.id == documentID && !$0.isTrashed }) {
                Button {
                    jumpToOriginPDF(for: card)
                } label: {
                    Text("查看原文")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(brandTint)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 2)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.97))
            }
        }
    }

    private func sourceContextReviewHistory(_ card: Flashcard) -> some View {
        let logs = store.allReviewLogs.filter { $0.cardID == card.id }.sorted {
            if $0.reviewedAt != $1.reviewedAt { return $0.reviewedAt > $1.reviewedAt }
            return $0.id < $1.id
        }
        return sourceContextSurface {
            HStack(alignment: .firstTextBaseline) {
                Text("下次复习")
                    .foregroundStyle(palette.secondaryText.color)
                Spacer(minLength: 4)
                if card.dueAt <= Date() {
                    Text("已到期")
                        .foregroundStyle(brandTint)
                } else {
                    Text(card.dueAt, format: .dateTime.month().day().hour().minute())
                        .foregroundStyle(palette.primaryText.color)
                }
            }
            .font(MarginTokens.Typography.caption)
            DisclosureGroup {
                if logs.isEmpty {
                    Text("暂无复习记录")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, MarginTokens.Spacing.sm)
                } else {
                    LazyVStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                        ForEach(logs) { log in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(log.reviewedAt,
                                         format: .dateTime.year().month().day().hour().minute())
                                        .foregroundStyle(palette.secondaryText.color)
                                    Spacer(minLength: 4)
                                    Text(log.rating.displayTitle)
                                        .foregroundStyle(log.rating == .again
                                            ? palette.statusWarning.color : brandTint)
                                }
                                HStack(spacing: 6) {
                                    Text("间隔 \(log.scheduledDays, specifier: "%.1f") 天")
                                    Spacer(minLength: 4)
                                    Text("\(Double(log.durationMs) / 1000, specifier: "%.1f") 秒")
                                }
                                .foregroundStyle(palette.mutedText.color)
                            }
                            .font(MarginTokens.Typography.microNumeric)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.top, MarginTokens.Spacing.sm)
                }
            } label: {
                Text("复习记录 (\(logs.count))")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.primaryText.color)
            }
            .tint(brandTint)
            .accessibilityIdentifier("review.context.sourceCard.history")
        }
    }

    @ViewBuilder
    private func sourceContextText(_ text: String, colorIndex: Int) -> some View {
        let plain = ProgressiveClozeEngine.parse(text).plainText
        if NativeMathInlineTokenizer.containsMathDelimiters(plain) {
            MixedMathMarkdownView(
                source: plain,
                palette: palette,
                fontSize: 12,
                accentColorIndex: colorIndex
            )
        } else {
            Text(OfflineFormulaTextFormatter.beautify(plain))
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func sourceContextTags(_ tags: [String]) -> some View {
        if !tags.isEmpty {
            Text(tags.map { $0.hasPrefix("#") ? $0 : "#\($0)" }.joined(separator: "  "))
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(brandTint)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sourceContextSurface<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            content()
        }
        .padding(MarginTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.cardBackground.color,
                    in: RoundedRectangle(cornerRadius: MarginTokens.Radius.control))
        .overlay {
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control)
                .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        }
    }
}
