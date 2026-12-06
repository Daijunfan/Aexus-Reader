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
    // MARK: - 4. Right Origin & MindMap Context Drawer (34pt Subbar + Live 5-Theme PDF Render)

    var rightOriginContextDrawer: some View {
        VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(rightDrawerTab.mn4IconKind, size: 13.5, lineWidth: 1.48)
                        .foregroundStyle(palette.secondaryText.color)
                    Text(rightDrawerTab.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("review.context.headerTitle")

                Spacer(minLength: MarginTokens.Spacing.xs)

                if let card = currentCard {
                    Button {
                        if rightDrawerTab == .mindMapPosition
                            || (rightDrawerTab == .sourceCard && card.sourceNodeID != nil) {
                            jumpToOriginMindMapNode(for: card)
                        } else {
                            jumpToOriginPDF(for: card)
                        }
                    } label: {
                        MarginMN4Icon(.excerptJumpSource, size: 14.5, lineWidth: 1.48)
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                    .disabled(rightDrawerTab == .mindMapPosition
                        ? card.sourceNodeID == nil
                        : card.sourceNodeID == nil && card.sourceExcerptID == nil && card.documentID == nil)
                    .help(rightDrawerTab == .mindMapPosition || (rightDrawerTab == .sourceCard && card.sourceNodeID != nil)
                        ? "在脑图中查看原卡片 (M)" : "查看原文出处 (S / ⌘L)")
                    .accessibilityLabel("查看所选对照内容的出处")
                }

                Button {
                    withAnimation(reviewAnimation(MarginTokens.Motion.panelSpring)) {
                        isRightContextOpen = false
                    }
                } label: {
                    MarginMN4Icon(.closeCross, size: 12.5, lineWidth: 1.48)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                .help("收起右侧对照抽屉")
                .accessibilityLabel("收起右侧对照抽屉")
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: MarginTokens.mindMapSubToolbarHeight)
            .background(palette.mindMapSubbarBackground.color)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
            }

            if let card = currentCard {
                switch rightDrawerTab {
                case .sourceCard:
                    rightSourceCardTab(card: card)
                case .dualSplit:
                    GeometryReader { splitGeo in
                        VStack(spacing: 0) {
                            VStack(spacing: 0) {
                                rightOriginalBookPDFTab(card: card, compactMode: true)
                            }
                            .frame(height: max(180, splitGeo.size.height * 0.54))

                            Rectangle()
                                .fill(palette.divider.color)
                                .frame(height: MarginTokens.Stroke.hairline)

                            VStack(spacing: 0) {
                                HStack(spacing: MarginTokens.Spacing.xs) {
                                    MarginMN4Icon(.mindMapTree, size: 11.5, lineWidth: 1.38)
                                        .foregroundStyle(palette.secondaryText.color)
                                    Text(MarginMN4Strings.Review.mindMapContext)
                                        .font(MarginTokens.Typography.sectionHeader)
                                        .foregroundStyle(palette.secondaryText.color)
                                    Spacer()
                                }
                                .padding(.horizontal, MarginTokens.Spacing.md)
                                .frame(height: 26)
                                .background(palette.mindMapSubbarBackground.color)

                                Rectangle()
                                    .fill(palette.divider.color)
                                    .frame(height: MarginTokens.Stroke.hairline)

                                rightMindMapNeighborhoodTab(card: card, showSectionHeader: false)
                            }
                            .frame(maxHeight: .infinity)
                        }
                    }
                case .originalBookPDF:
                    rightOriginalBookPDFTab(card: card, compactMode: false)
                case .mindMapPosition:
                    rightMindMapNeighborhoodTab(card: card, showSectionHeader: true)
                }
            } else {
                VStack(spacing: MarginTokens.Spacing.sm) {
                    MarginMN4Icon(.studySegmentReader, size: 22, lineWidth: 1.38)
                        .foregroundStyle(palette.mutedText.withOpacity(0.55).color)
                    Text("选中复习卡片后在此查看原卡片、脑图与文档上下文")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, MarginTokens.Spacing.xl)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.sidebarBackground.color)
            }
        }
        .background(palette.sidebarBackground.color)
    }

    @ViewBuilder
    private func rightOriginalBookPDFTab(card: Flashcard, compactMode: Bool = false) -> some View {
        let doc = card.documentID.flatMap { did in
            store.documents.first(where: { $0.id == did })
        }

        if let doc, doc.format == .pdf {
            let basePage = Self.normalizedPageIndex(card.pageIndex, pageCount: doc.pageCount)
            let displayPage = min(max(0, basePage + pdfPreviewPageOffset), max(0, doc.pageCount - 1))
            VStack(spacing: 0) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(.libraryDocuments, size: 12, lineWidth: 1.38)
                        .foregroundStyle(palette.secondaryText.color)
                    Text(doc.title)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)

                    Spacer(minLength: MarginTokens.Spacing.xxs)

                    HStack(spacing: 2) {
                        Button {
                            pdfPreviewPageOffset = max(-basePage, pdfPreviewPageOffset - 1)
                        } label: {
                            MarginMN4Icon(.chevronLeft, size: 9.5, lineWidth: 1.38)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))

                        Button {
                            pdfPreviewPageOffset = 0
                        } label: {
                            Text("p.\(displayPage + 1)/\(max(1, doc.pageCount))")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(pdfPreviewPageOffset == 0 ? brandTint : palette.secondaryText.color)
                                .padding(.horizontal, 4)
                                .frame(height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))
                        .help("回到摘录所在页 p.\(basePage + 1)")

                        Button {
                            pdfPreviewPageOffset = min(max(0, doc.pageCount - 1 - basePage), pdfPreviewPageOffset + 1)
                        } label: {
                            MarginMN4Icon(.chevronRight, size: 9.5, lineWidth: 1.38)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))
                    }
                    .foregroundStyle(palette.secondaryText.color)

                    HStack(spacing: 2) {
                        Button {
                            let cur = pdfPreviewZoomScale == 0 ? 1.0 : pdfPreviewZoomScale
                            pdfPreviewZoomScale = max(0.7, cur - 0.25)
                        } label: {
                            MarginMN4Icon(.minus, size: 9.5, lineWidth: 1.38)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))

                        Button {
                            pdfPreviewZoomScale = 0.0
                        } label: {
                            Text("适宽")
                                .font(MarginTokens.Typography.microNumeric)
                                .padding(.horizontal, 4)
                                .frame(height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))

                        Button {
                            let cur = pdfPreviewZoomScale == 0 ? 1.0 : pdfPreviewZoomScale
                            pdfPreviewZoomScale = min(2.5, cur + 0.25)
                        } label: {
                            MarginMN4Icon(.plus, size: 9.5, lineWidth: 1.38)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.94))
                    }
                    .foregroundStyle(palette.secondaryText.color)
                }
                .padding(.horizontal, MarginTokens.Spacing.md)
                .frame(height: 28)
                .background(palette.sidebarBackground.color)

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)

                ReviewContextPDFPageView(
                    filePath: doc.filePath,
                    pageIndex: displayPage,
                    highlightRect: pdfPreviewPageOffset == 0 ? card.highlightRect : nil,
                    colorIndex: card.colorIndex,
                    zoomScale: pdfPreviewZoomScale,
                    themePreset: store.theme,
                    preserveImageColors: store.darkModePreserveImageColors
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !compactMode {
                    Rectangle()
                        .fill(palette.divider.color)
                        .frame(height: MarginTokens.Stroke.hairline)

                    HStack(spacing: MarginTokens.Spacing.xs) {
                        Text("卡片来自 p.\(basePage + 1)")
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                        Spacer()
                        Button {
                            jumpToOriginPDF(for: card)
                        } label: {
                            HStack(spacing: 3) {
                                Text("查看原书")
                                    .font(MarginTokens.Typography.microNumeric)
                                MarginMN4Icon(.excerptJumpSource, size: 10.5, lineWidth: 1.38)
                            }
                            .foregroundStyle(brandTint)
                            .padding(.horizontal, MarginTokens.Spacing.xs)
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))
                    }
                    .padding(.horizontal, MarginTokens.Spacing.md)
                    .frame(height: 28)
                    .background(palette.sidebarBackground.color)
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                    if let doc {
                        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                            HStack(spacing: MarginTokens.Spacing.sm) {
                                MarginMN4Icon(.libraryDocuments, size: 16.5, lineWidth: 1.58)
                                    .foregroundStyle(palette.secondaryText.color)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(doc.title)
                                        .font(MarginTokens.Typography.subbarTitle)
                                        .foregroundStyle(palette.primaryText.color)
                                    Text("\(doc.format.rawValue.uppercased()) · P.\((card.pageIndex ?? 0) + 1)")
                                        .font(MarginTokens.Typography.microNumeric)
                                        .foregroundStyle(palette.mutedText.color)
                                }
                                Spacer()
                                Button {
                                    jumpToOriginPDF(for: card)
                                } label: {
                                    HStack(spacing: 3) {
                                        Text("查看原书")
                                            .font(MarginTokens.Typography.microNumeric)
                                        MarginMN4Icon(.excerptJumpSource, size: 12, lineWidth: 1.50)
                                    }
                                    .foregroundStyle(brandTint)
                                    .padding(.horizontal, MarginTokens.Spacing.xs)
                                    .padding(.vertical, 2)
                                }
                                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))
                            }

                            let textSnippet: String = {
                                if let eid = card.sourceExcerptID,
                                   let ex = reviewExcerpts(for: card).first(where: { $0.id == eid }), !ex.text.isEmpty {
                                    return ex.text
                                }
                                if reviewCardResources.cardID == card.id,
                                   !reviewCardResources.sourceText.isEmpty {
                                    return reviewCardResources.sourceText
                                }
                                return ProgressiveClozeEngine.parse(card.backContent).plainText
                            }()

                            if !textSnippet.isEmpty {
                                HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(MarginTokens.swatch(card.colorIndex).cardHeader.color)
                                        .frame(width: 3)
                                    Text(textSnippet)
                                        .font(MarginTokens.Typography.cardBody)
                                        .foregroundStyle(MarginTokens.readerPaperInk(for: store.theme).color)
                                        .lineSpacing(4)
                                        .textSelection(.enabled)
                                }
                                .padding(MarginTokens.Spacing.md)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .fill(MarginTokens.readerPaperBackground(for: store.theme).color)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                                )
                            }
                        }
                        .padding(MarginTokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.cardBackground.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                    } else {
                        VStack(spacing: MarginTokens.Spacing.xs) {
                            MarginMN4Icon(.libraryReview, size: 22, lineWidth: 1.38)
                                .foregroundStyle(palette.mutedText.withOpacity(0.55).color)
                            Text("独立复习卡，未关联具体文档页码")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.vertical, MarginTokens.Spacing.xxl)
                        .frame(maxWidth: .infinity)
                    }

                    if !compactMode && card.sourceNodeID != nil {
                        Button {
                            rightDrawerTab = .mindMapPosition
                        } label: {
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                MarginMN4Icon(.mindMapTree, size: 12.5, lineWidth: 1.38)
                                Text("查看脑图结构位置")
                                    .font(MarginTokens.Typography.subbarTitle)
                                Spacer()
                                MarginMN4Icon(.chevronRight, size: 10, lineWidth: 1.38)
                            }
                            .foregroundStyle(brandTint)
                            .padding(MarginTokens.Spacing.md)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(palette.selectionFill.color)
                            )
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.98))
                    }
                }
                .padding(MarginTokens.Spacing.lg)
            }
        }
    }

    private func rightMindMapNeighborhoodTab(card: Flashcard, showSectionHeader: Bool = true) -> some View {
        let ssNodes = reviewNodes(for: card)
        let nodeByID = Dictionary(uniqueKeysWithValues: ssNodes.map { ($0.id, $0) })
        let activeNode = card.sourceNodeID.flatMap { nodeByID[$0] }
        let crossLinks = reviewCrossLinks(for: card).filter {
            $0.sourceNodeID == activeNode?.id || $0.targetNodeID == activeNode?.id
        }

        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                if let node = activeNode {
                    let ancestors = buildAncestorChain(for: node, nodeByID: nodeByID)
                    let siblings = ssNodes
                        .filter { $0.parentID == node.parentID && $0.id != node.id }
                        .sorted { $0.sortOrder < $1.sortOrder }
                    let children = ssNodes
                        .filter { $0.parentID == node.id }
                        .sorted { $0.sortOrder < $1.sortOrder }

                    if showSectionHeader {
                        Text(MarginMN4Strings.Review.mindMapContext)
                            .font(MarginTokens.Typography.sectionHeader)
                            .foregroundStyle(palette.mutedText.color)
                    }

                    ForEach(Array(ancestors.enumerated()), id: \.element.id) { idx, anc in
                        VStack(alignment: .leading, spacing: 0) {
                            mindMapMiniNodeCard(node: anc, isCurrent: false, badge: idx == 0 ? "根分支" : "上级")
                            HStack {
                                Rectangle()
                                    .fill(palette.divider.color)
                                    .frame(width: MarginTokens.Stroke.hairline, height: 10)
                                    .padding(.leading, 16)
                                Spacer()
                            }
                        }
                    }

                    mindMapMiniNodeCard(node: node, isCurrent: true, badge: "当前卡片")

                    if !children.isEmpty {
                        LazyVStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                            HStack(spacing: MarginTokens.Spacing.xxs) {
                                MarginMN4Icon(.mindMapAddChild, size: 11.5, lineWidth: 1.38)
                                    .foregroundStyle(palette.mutedText.color)
                                Text("子卡片 (\(children.count))")
                                    .font(MarginTokens.Typography.microNumeric)
                                    .foregroundStyle(palette.secondaryText.color)
                            }
                            .padding(.leading, MarginTokens.Spacing.sm)

                            ForEach(children) { child in
                                mindMapMiniNodeCard(
                                    node: child,
                                    isCurrent: false,
                                    badge: isBackRevealed ? nil : "翻面后展开",
                                    maskBody: !isBackRevealed
                                )
                                .padding(.leading, MarginTokens.Spacing.lg)
                            }
                        }
                    }

                    if !siblings.isEmpty {
                        LazyVStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                            Text("同级卡片 (\(siblings.count))")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(palette.mutedText.color)
                            ForEach(siblings) { sib in
                                let rawSibText = sib.title.isEmpty ? sib.bodyText : sib.title
                                HStack(alignment: .firstTextBaseline, spacing: MarginTokens.Spacing.xs) {
                                    Circle()
                                        .fill(MarginTokens.swatch(sib.colorIndex).cardHeader.color)
                                        .frame(width: 5.5, height: 5.5)
                                    contextDrawerRichText(
                                        rawSibText,
                                        fontSize: 11.5,
                                        weight: .regular,
                                        color: palette.secondaryText.color,
                                        colorIndex: sib.colorIndex,
                                        lineLimit: 2
                                    )
                                }
                            }
                        }
                        .padding(MarginTokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.cardBackground.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                    }

                    if !crossLinks.isEmpty {
                        LazyVStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                            Text("关联连线 (\(crossLinks.count))")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(palette.mutedText.color)
                            ForEach(crossLinks) { link in
                                let otherID = (link.sourceNodeID == node.id) ? link.targetNodeID : link.sourceNodeID
                                let otherNode = nodeByID[otherID]
                                let otherTitle = otherNode?.title ?? "关联节点"
                                HStack(alignment: .firstTextBaseline, spacing: MarginTokens.Spacing.xs) {
                                    MarginMN4Icon(.mindMapCrossLinkArc, size: 11.5, lineWidth: 1.38)
                                        .foregroundStyle(palette.crossLinkAccent.color)
                                    contextDrawerRichText(
                                        otherTitle,
                                        fontSize: 11.5,
                                        weight: .regular,
                                        color: palette.primaryText.color,
                                        colorIndex: otherNode?.colorIndex ?? node.colorIndex,
                                        lineLimit: 1
                                    )
                                }
                            }
                        }
                        .padding(MarginTokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.cardBackground.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .stroke(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                    }

                    VStack(spacing: MarginTokens.Spacing.xs) {
                        Button {
                            jumpToOriginMindMapNode(for: card)
                        } label: {
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                MarginMN4Icon(.mindMapFocusTarget, size: 12.5, lineWidth: 1.38)
                                Text("在脑图画布中定位 (M)")
                                Spacer()
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(brandTint)
                            .padding(.horizontal, MarginTokens.Spacing.md)
                            .padding(.vertical, MarginTokens.Spacing.xs)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(palette.selectionFill.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(brandTint.opacity(0.32), lineWidth: MarginTokens.Stroke.hairline)
                            )
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.98))

                        Button {
                            selectedBranchRootNodeID = node.parentID ?? node.id
                            syncCurrentCardSelection()
                        } label: {
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                MarginMN4Icon(.mindMapTree, size: 12.5, lineWidth: 1.38)
                                Text("仅筛选此分支复习")
                                Spacer()
                            }
                            .font(MarginTokens.Typography.subbarTitle)
                            .foregroundStyle(palette.primaryText.color)
                            .padding(.horizontal, MarginTokens.Spacing.md)
                            .padding(.vertical, MarginTokens.Spacing.xs)
                        }
                        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .secondary(palette: palette), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.98))
                    }
                } else {
                    VStack(spacing: MarginTokens.Spacing.sm) {
                        MarginMN4Icon(.mindMapTree, size: 22, lineWidth: 1.38)
                            .foregroundStyle(palette.mutedText.withOpacity(0.55).color)
                        Text("该卡片未关联脑图节点")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                }
            }
            .padding(MarginTokens.Spacing.lg)
        }
    }

    private func contextDrawerCleanText(_ raw: String) -> String {
        let stripped = ProgressiveClozeEngine.parse(raw).plainText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped
    }

    @ViewBuilder
    private func contextDrawerRichText(
        _ raw: String,
        fontSize: CGFloat,
        weight: Font.Weight,
        color: Color,
        colorIndex: Int,
        lineLimit: Int?
    ) -> some View {
        let cleaned = contextDrawerCleanText(raw)
        if NativeMathInlineTokenizer.containsMathDelimiters(cleaned)
            || cleaned.contains("\\frac")
            || cleaned.contains("\\sum")
            || cleaned.contains("\\int") {
            let normalizedMath = cleaned.contains("$") ? cleaned : "$\(cleaned)$"
            MixedMathMarkdownView(
                source: normalizedMath,
                palette: palette,
                fontSize: fontSize,
                accentColorIndex: colorIndex
            )
            .lineLimit(lineLimit)
        } else {
            Text(OfflineFormulaTextFormatter.beautify(cleaned))
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(color)
                .lineLimit(lineLimit)
        }
    }

    private func mindMapMiniNodeCard(
        node: MindMapNode,
        isCurrent: Bool,
        badge: String?,
        maskBody: Bool = false
    ) -> some View {
        let swatch = MarginTokens.swatch(node.colorIndex).cardHeader.color
        let cleanTitle = contextDrawerCleanText(node.title)
        let cleanBody = contextDrawerCleanText(node.bodyText)
        let bodyRedundantWithTitle = !cleanTitle.isEmpty && !cleanBody.isEmpty
            && FlashcardDeckGenerator.isTitleRedundantWithBody(title: cleanTitle, body: cleanBody)
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: MarginTokens.Spacing.xs) {
                Circle()
                    .fill(swatch)
                    .frame(width: 6.5, height: 6.5)
                contextDrawerRichText(
                    cleanTitle.isEmpty ? "无标题节点" : cleanTitle,
                    fontSize: 12,
                    weight: isCurrent ? .semibold : .medium,
                    color: palette.primaryText.color,
                    colorIndex: node.colorIndex,
                    lineLimit: 2
                )
                Spacer(minLength: MarginTokens.Spacing.xxs)
                if let badge {
                    Text(badge)
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(isCurrent ? brandTint : palette.mutedText.color)
                }
            }
            if !maskBody && !cleanBody.isEmpty && !bodyRedundantWithTitle {
                contextDrawerRichText(
                    cleanBody,
                    fontSize: 11.5,
                    weight: .regular,
                    color: palette.secondaryText.color,
                    colorIndex: node.colorIndex,
                    lineLimit: 2
                )
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.md)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                .fill(isCurrent ? palette.selectionFill.color : palette.cardBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                .stroke(isCurrent ? brandTint.opacity(0.65) : palette.cardBorder.color, lineWidth: isCurrent ? MarginTokens.Stroke.card : MarginTokens.Stroke.hairline)
        )
    }

    func buildAncestorChain(for node: MindMapNode, nodeByID: [String: MindMapNode]) -> [MindMapNode] {
        var chain: [MindMapNode] = []
        var visited = Set<String>([node.id])
        var curParentID = node.parentID
        while let pid = curParentID, !visited.contains(pid), let pNode = nodeByID[pid] {
            visited.insert(pid)
            chain.append(pNode)
            curParentID = pNode.parentID
        }
        return chain.reversed()
    }

}
