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
        LazyVStack(alignment: .leading, spacing: XmindTheme.Spacing.sm) {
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
        HStack(alignment: .firstTextBaseline, spacing: XmindTheme.Spacing.xs) {
            if block.listDepth > 0 {
                Text(block.marker ?? "")
                    .font(XmindTheme.Typography.control)
                    .foregroundStyle(palette.secondaryText)
                    .frame(minWidth: XmindTheme.Metrics.opticalIcon, alignment: .trailing)
            }
            if let table = block.table {
                DetailMarkdownTableView(table: table)
            } else if block.thematicBreak {
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: XmindTheme.hairline(for: displayScale))
                    .padding(.vertical, XmindTheme.Spacing.xs)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if block.code {
                Text(block.text)
                    .font(XmindTheme.Typography.control.monospaced())
                    .lineSpacing(XmindTheme.Spacing.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(XmindTheme.Spacing.sm)
                    .background(palette.controlFill,
                                in: RoundedRectangle(cornerRadius: XmindTheme.Radius.control,
                                                     style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: XmindTheme.Radius.control,
                                         style: .continuous)
                            .strokeBorder(palette.separator,
                                          lineWidth: XmindTheme.hairline(for: displayScale))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            } else {
                Text(block.text)
                    .font(block.heading.map { level in
                        level == 1 ? XmindTheme.Typography.heading
                            : XmindTheme.Typography.control.weight(.semibold)
                    } ?? XmindTheme.Typography.control)
                    .lineSpacing(XmindTheme.Spacing.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(block.quoteDepth > 0 ? palette.secondaryText : palette.primaryText)
        .textSelection(.enabled)
        .padding(.leading, block.quoteDepth > 0 ? XmindTheme.Spacing.md : 0)
        .overlay(alignment: .leading) {
            if block.quoteDepth > 0 {
                Rectangle().fill(palette.border)
                    .frame(width: XmindTheme.Stroke.border)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, CGFloat(max(0, min(8, block.listDepth - 1))) * XmindTheme.Spacing.md +
                 CGFloat(max(0, min(8, block.quoteDepth - 1))) * XmindTheme.Spacing.sm)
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
