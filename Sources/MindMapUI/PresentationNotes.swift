import SwiftUI
import Foundation

/// Presentation-only Markdown rendering. The surrounding panel owns scrolling
/// and its height limit; this view retains native selectable text.
@MainActor
struct PresentationNotesContent: View {
    private let source: String
    @StateObject private var preview: PresentationNotesPreview
    @Environment(\.displayScale) private var displayScale
    @Environment(\.presentationChromeDark) private var chromeDark

    init(_ source: String) {
        self.source = source
        _preview = StateObject(wrappedValue: PresentationNotesPreview(source: source))
    }

    var body: some View {
        let palette = PresentationChromePalette.resolve(dark: chromeDark)
        LazyVStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
            ForEach(preview.blocks) { block in
                notesBlock(block, palette: palette)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(palette.accent)
        .textSelection(.enabled)
        .onChange(of: source) { _, value in preview.update(value) }
    }

    private func notesBlock(_ block: TopicNotesPreview.Block, palette: PresentationChromePalette) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: MindMapTheme.Spacing.xs) {
            if block.listDepth > 0 {
                Text(block.marker ?? "")
                    .font(MindMapTheme.Typography.control)
                    .foregroundStyle(palette.secondaryText)
                    .frame(minWidth: MindMapTheme.Metrics.opticalIcon, alignment: .trailing)
            }
            if let table = block.table {
                DetailMarkdownTableView(table: table)
            } else if block.thematicBreak {
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: MindMapTheme.hairline(for: displayScale))
                    .padding(.vertical, MindMapTheme.Spacing.xs)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if block.code {
                Text(block.text)
                    .font(MindMapTheme.Typography.control.monospaced())
                    .lineSpacing(MindMapTheme.Spacing.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(MindMapTheme.Spacing.sm)
                    .background(palette.controlFill,
                                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control,
                                                     style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control,
                                         style: .continuous)
                            .strokeBorder(palette.separator,
                                          lineWidth: MindMapTheme.hairline(for: displayScale))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            } else {
                Text(block.text)
                    .font(block.heading.map { level in
                        level == 1 ? MindMapTheme.Typography.heading
                            : MindMapTheme.Typography.control.weight(.semibold)
                    } ?? MindMapTheme.Typography.control)
                    .lineSpacing(MindMapTheme.Spacing.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(block.quoteDepth > 0 ? palette.secondaryText : palette.primaryText)
        .textSelection(.enabled)
        .padding(.leading, block.quoteDepth > 0 ? MindMapTheme.Spacing.md : 0)
        .overlay(alignment: .leading) {
            if block.quoteDepth > 0 {
                Rectangle().fill(palette.border)
                    .frame(width: MindMapTheme.Stroke.border)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, CGFloat(max(0, min(8, block.listDepth - 1))) * MindMapTheme.Spacing.md +
                 CGFloat(max(0, min(8, block.quoteDepth - 1))) * MindMapTheme.Spacing.sm)
    }
}

/// Presentation notes refresh synchronously when their source changes.
@MainActor
private final class PresentationNotesPreview: ObservableObject {
    @Published private(set) var blocks: [TopicNotesPreview.Block] = []
    private var source: String?

    init(source: String) { update(source) }

    func update(_ value: String) {
        guard source != value else { return }
        source = value
        blocks = value.isEmpty ? [] : TopicNotesPreview.parsedBlocks(value)
    }
}
