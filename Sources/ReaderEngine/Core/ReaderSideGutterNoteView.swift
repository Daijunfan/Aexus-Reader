import SwiftUI
import AppKit
import CoreImage
import AexusCore

// MARK: - Page Margin Expansion (`Extend` / 页边留白) Card Gutter (Shared by EPUB, Markdown & Image Readers)

struct ReaderMarginExtendGutterView: View {
    @ObservedObject var store: AexusWorkspaceStore
    let documentID: String
    let pageIndex: Int
    let paperColor: Color
    let excerpts: [Excerpt]
    let sectionLabel: String

    @State private var quickMarginNoteDraft: String = ""
    @State private var isAddingMarginNote: Bool = false
    @State private var editingExcerpt: Excerpt? = nil
    @State private var editingCommentDraft: String = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = store.palette

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AexusTokens.Spacing.xs) {
                ReaderIcon(.extendMargin, size: 13.5, lineWidth: 1.50)
                    .foregroundStyle(palette.secondaryText.color)
                Text("页边留白")
                    .font(AexusTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.secondaryText.color)
                if !excerpts.isEmpty {
                    Text("\(excerpts.count)")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.accent.color)
                }
                Spacer(minLength: AexusTokens.Spacing.xxs)
                Button {
                    withAnimation(AexusTokens.Motion.resolve(AexusTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        isAddingMarginNote.toggle()
                    }
                } label: {
                    ReaderIcon(.plus, size: 13.0, lineWidth: 1.50)
                        .foregroundStyle(palette.accent.color)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                .strokeBorder(palette.accent.withOpacity(palette.isDark ? 0.32 : 0.22).color, lineWidth: AexusTokens.Stroke.hairline)
                        )
                }
                .buttonStyle(.plain)
                .help(store.isDocumentReaderVisible ? "在当前文档添加页边批注" : "在留白区新建批注卡片")
            }
            .padding(.horizontal, AexusTokens.Spacing.md)
            .frame(height: AexusTokens.docTabBarHeight)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: AexusTokens.Stroke.hairline)
            }

            if isAddingMarginNote {
                VStack(alignment: .trailing, spacing: AexusTokens.Spacing.xs) {
                    TextField(
                        "",
                        text: $quickMarginNoteDraft,
                        prompt: Text(store.isDocumentReaderVisible ? "输入页边批注…" : "输入留白批注（自动入脑图）…").foregroundStyle(palette.mutedText.color)
                    )
                        .textFieldStyle(.plain)
                        .font(AexusTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(AexusTokens.Spacing.sm)
                        .background(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.card, style: .continuous)
                                .fill(palette.cardBackground.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.card, style: .continuous)
                                .strokeBorder(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.hairline)
                        )
                        .onSubmit {
                            commitQuickMarginCard()
                        }

                    HStack(spacing: AexusTokens.Spacing.xs) {
                        Button("取消") {
                            quickMarginNoteDraft = ""
                            isAddingMarginNote = false
                        }
                        .buttonStyle(.plain)
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)

                        Button(store.isDocumentReaderVisible ? "保存" : "制卡") {
                            commitQuickMarginCard()
                        }
                        .buttonStyle(.plain)
                        .disabled(quickMarginNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .font(AexusTokens.Typography.toolbarItem(selected: true))
                        .foregroundStyle(palette.accent.color)
                    }
                }
                .padding(.horizontal, AexusTokens.Spacing.md)
                .padding(.bottom, AexusTokens.Spacing.sm)
            }

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
                    if excerpts.isEmpty && !isAddingMarginNote {
                        VStack(alignment: .leading, spacing: AexusTokens.Spacing.xxs) {
                            Text(store.isDocumentReaderVisible ? "文档批注" : "留白即卡片")
                                .font(AexusTokens.Typography.sectionHeader)
                                .foregroundStyle(palette.secondaryText.color)
                            Text(store.isDocumentReaderVisible
                                 ? "划词高亮或点击右上角 +，将批注保存在当前文档。"
                                 : "划词摘录或点击右上角 +，即可在 \(sectionLabel) 旁生成双向联动的留白卡片。")
                                .font(AexusTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(AexusTokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    }

                    ForEach(excerpts) { ex in
                        marginCardItem(for: ex, palette: palette)
                    }
                }
                .padding(.horizontal, AexusTokens.Spacing.md)
                .padding(.vertical, AexusTokens.Spacing.xs)
            }
        }
        .background(
            ZStack {
                paperColor
                palette.subtleSurface.withOpacity(palette.isDark ? 0.38 : 0.34).color
            }
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(width: AexusTokens.Stroke.hairline)
        }
        .popover(item: $editingExcerpt) { excerpt in
            documentCommentEditor(for: excerpt)
        }
    }

    private func documentCommentEditor(for excerpt: Excerpt) -> some View {
        let palette = store.palette
        return VStack(alignment: .leading, spacing: AexusTokens.Spacing.md) {
            Text("编辑文档批注")
                .font(AexusTokens.Typography.sectionHeader)
                .foregroundStyle(palette.primaryText.color)

            TextEditor(text: $editingCommentDraft)
                .font(AexusTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .scrollContentBackground(.hidden)
                .padding(AexusTokens.Spacing.xs)
                .frame(minHeight: 120, maxHeight: 180)
                .background(palette.subtleSurface.color)
                .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control)
                        .strokeBorder(palette.divider.color, lineWidth: AexusTokens.Stroke.hairline)
                }
                .accessibilityLabel("文档批注内容")

            HStack {
                Spacer(minLength: 0)
                Button("取消") { editingExcerpt = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard store.updateExcerptComment(excerptID: excerpt.id, comment: editingCommentDraft) else { return }
                    editingExcerpt = nil
                }
                .keyboardShortcut(.defaultAction)
            }
            .foregroundStyle(palette.primaryText.color)
        }
        .padding(AexusTokens.Spacing.lg)
        .frame(width: 320)
        .background(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func commitQuickMarginCard() {
        let trimmed = quickMarginNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, store.readerAnnotationStudySetID != nil else { return }
        let (excerpt, _) = store.createExcerpt(
            documentID: documentID,
            pageIndex: pageIndex,
            kind: .text,
            text: trimmed,
            colorIndex: store.activeColorIndex,
            autoAddNode: store.isDocumentReaderVisible ? false : nil
        )
        guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
        quickMarginNoteDraft = ""
        isAddingMarginNote = false
    }

    private func marginCardItem(for ex: Excerpt, palette: AexusThemePalette) -> some View {
        let swatch = AexusTokens.swatch(ex.colorIndex)
        let linkedNode = store.isDocumentReaderVisible ? nil : ex.linkedNodeID.flatMap { nid in store.nodes.first(where: { $0.id == nid }) }
        let displayTitle = linkedNode?.title ?? ""
        let bodySnippet = ex.ocrText ?? ex.text
        let storedComment = ex.commentText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notePreview = storedComment.isEmpty ? (linkedNode?.comments.first?.content ?? "") : storedComment
        let paperInk = AexusTokens.readerPaperInk(for: store.theme).color

        return Button {
            if store.isDocumentReaderVisible {
                store.jumpToPDFSource(ofExcerpt: ex)
            } else if store.studyLinkMode.linksDocumentToMap, let node = linkedNode {
                _ = store.focusLinkedMindMapNodeGently(node.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if !displayTitle.isEmpty {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        Text(displayTitle)
                            .font(AexusTokens.Typography.sectionHeader)
                            .foregroundStyle(palette.primaryText.color)
                            .lineLimit(1)
                        Spacer(minLength: AexusTokens.Spacing.xxs)
                        if linkedNode != nil {
                            ReaderIcon(.excerptJumpSource, size: 13.0, lineWidth: 1.50)
                                .foregroundStyle(palette.secondaryText.color)
                        }
                    }
                    .padding(.horizontal, AexusTokens.Spacing.sm)
                    .padding(.vertical, 5)
                    .background(swatch.headerFill(isDark: palette.isDark).color)
                }

                if !bodySnippet.isEmpty && bodySnippet != displayTitle {
                    Text(bodySnippet)
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(paperInk)
                        .lineSpacing(2)
                        .lineLimit(3)
                        .padding(.horizontal, AexusTokens.Spacing.sm)
                        .padding(.vertical, AexusTokens.Spacing.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.cardElevatedBackground.color)
                }

                if !notePreview.isEmpty {
                    Rectangle()
                        .fill(palette.dashedSeparator.color)
                        .frame(height: AexusTokens.Stroke.hairline)
                    Text(notePreview)
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .lineLimit(2)
                        .padding(.horizontal, AexusTokens.Spacing.sm)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.cardElevatedBackground.color)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.card, style: .continuous)
                    .strokeBorder(swatch.borderStroke(isDark: palette.isDark).color, lineWidth: AexusTokens.Stroke.subtle)
            )
            .readerShadow(AexusTokens.Elevation.card(isDark: palette.isDark))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if store.isDocumentReaderVisible {
                Button("编辑批注") {
                    editingCommentDraft = store.database.getExcerpt(id: ex.id)?.commentText ?? ""
                    editingExcerpt = ex
                }
            }
        }
        .disabled(!store.isDocumentReaderVisible && linkedNode == nil)
        .help(store.isDocumentReaderVisible ? "定位到文档摘录" : (linkedNode != nil ? "点击定位到脑图卡片" : "页边摘录"))
    }
}

