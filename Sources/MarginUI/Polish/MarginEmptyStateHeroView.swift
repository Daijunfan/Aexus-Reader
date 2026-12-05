import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import MarginCore

// MARK: - Empty-State Presets

public enum MarginEmptyStatePreset: String, CaseIterable, Sendable {
    case emptyDocuments
    case emptyStudySets
    case emptyMindMap
    case emptyOutline
    case emptyReviewQueue
    case reviewAllCaughtUp
    case emptySearchResults
    case emptyTrash

    // Compatibility metadata; rendering uses the shared MarginMN4Icon vector catalog.
    public var iconName: String {
        switch self {
        case .emptyDocuments: return "book.pages"
        case .emptyStudySets, .emptyMindMap: return "point.3.connected.trianglepath.dotted"
        case .emptyOutline: return "list.bullet.indent"
        case .emptyReviewQueue: return "rectangle.on.rectangle.angled"
        case .reviewAllCaughtUp: return "checkmark.circle"
        case .emptySearchResults: return "magnifyingglass"
        case .emptyTrash: return "trash"
        }
    }

    public var title: String {
        switch self {
        case .emptyDocuments: return "暂无文档"
        case .emptyStudySets: return "暂无学习集"
        case .emptyMindMap: return "空白脑图画布"
        case .emptyOutline: return "暂无大纲条目"
        case .emptyReviewQueue: return "暂无复习卡片组"
        case .reviewAllCaughtUp: return "已完成今日到期复习"
        case .emptySearchResults: return "未找到匹配内容"
        case .emptyTrash: return "回收站为空"
        }
    }

    public var subtitle: String {
        switch self {
        case .emptyDocuments: return "导入 PDF、EPUB、Markdown 或图片开始阅读，亦可直接将文件拖入此处。"
        case .emptyStudySets: return "新建学习集，将关联文档、摘录与脑图整理在一起。"
        case .emptyMindMap: return "从文档划词摘录，或双击画布空白处新建卡片。"
        case .emptyOutline: return "添加卡片后，可在这里按层级整理结构化大纲。"
        case .emptyReviewQueue: return "在学习集中将重点卡片加入复习卡片组。"
        case .reviewAllCaughtUp: return "今日到期卡片已全部完成，可返回学习集继续精读。"
        case .emptySearchResults: return "请尝试更换关键词，或清除当前筛选条件。"
        case .emptyTrash: return "移入回收站的文档与学习集会显示在这里。"
        }
    }

    public var shortcutHints: [(keys: String, label: String)] {
        switch self {
        case .emptyDocuments:
            return [("⌘O", "导入文档"), ("⌘N", "新建学习集"), ("⌘F", "搜索")]
        case .emptyStudySets:
            return [("⌘N", "新建学习集"), ("⇧⌘N", "新建文件夹"), ("⇧⌘T", "切换主题")]
        case .emptyMindMap:
            return [("⌘E", "摘录成卡"), ("⇧⌘O", "框选 OCR")]
        case .emptyOutline:
            return [("Return", "新建同级"), ("Tab", "缩进子级"), ("⇧Tab", "提升层级")]
        case .emptyReviewQueue, .reviewAllCaughtUp:
            return [("⌘2", "返回学习集"), ("⌘K", "全库检索")]
        case .emptySearchResults:
            return [("⌘F", "聚焦搜索"), ("⌘K", "全库检索")]
        case .emptyTrash:
            return [("⌘1", "返回文档"), ("⌘2", "返回学习集")]
        }
    }
}

// MARK: - Understated Native MarginNote 4 Empty State (Zero Loud Solid Blue Pill)

public struct MarginEmptyStateHeroView: View {
    public let preset: MarginEmptyStatePreset
    public let palette: MarginThemePalette
    public var primaryActionTitle: String?
    public var primaryActionIcon: String?
    public var secondaryActionTitle: String?
    public var onPrimaryAction: (() -> Void)?
    public var onSecondaryAction: (() -> Void)?
    public var onDropFileURLs: (([URL]) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTargeted: Bool = false

    public init(
        preset: MarginEmptyStatePreset,
        palette: MarginThemePalette,
        primaryActionTitle: String? = nil,
        primaryActionIcon: String? = nil,
        secondaryActionTitle: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        onDropFileURLs: (([URL]) -> Void)? = nil
    ) {
        self.preset = preset
        self.palette = palette
        self.primaryActionTitle = primaryActionTitle
        self.primaryActionIcon = primaryActionIcon
        self.secondaryActionTitle = secondaryActionTitle
        self.onPrimaryAction = onPrimaryAction
        self.onSecondaryAction = onSecondaryAction
        self.onDropFileURLs = onDropFileURLs
    }

    private typealias ResolvedAction = (title: String, handler: () -> Void)

    private var showsFileDropTarget: Bool {
        onDropFileURLs != nil && isDropTargeted
    }

    private var illustrationKind: MarginMN4IconKind {
        switch preset {
        case .emptyDocuments: return .libraryDocuments
        case .emptyStudySets: return .libraryStudySets
        case .emptyMindMap: return .libraryMindMap
        case .emptyOutline: return .outlineHierarchy
        case .emptyReviewQueue: return .libraryReview
        case .reviewAllCaughtUp: return .checkmark
        case .emptySearchResults: return .search
        case .emptyTrash: return .libraryTrash
        }
    }

    private var resolvedPrimaryIconKind: MarginMN4IconKind? {
        guard let raw = primaryActionIcon?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            switch preset {
            case .emptyDocuments: return .importDocument
            case .emptyStudySets: return .libraryStudySets
            case .emptyReviewQueue: return .libraryReview
            default: return nil
            }
        }
        if raw.contains("doc") || raw.contains("import") || raw.contains("tray") {
            return .importDocument
        }
        if raw.contains("xmark") || raw.contains("clear") {
            return .closeCross
        }
        if raw.contains("magnifyingglass") || raw.contains("search") {
            return .search
        }
        if raw.contains("plus") || raw.contains("add") {
            return preset == .emptyStudySets ? .libraryAddStudySet : .plus
        }
        return nil
    }

    private var resolvedPrimaryAction: ResolvedAction? {
        resolveAction(title: primaryActionTitle, handler: onPrimaryAction)
    }

    private var resolvedSecondaryAction: ResolvedAction? {
        resolveAction(title: secondaryActionTitle, handler: onSecondaryAction)
    }

    private var visibleAction: ResolvedAction? {
        resolvedPrimaryAction ?? resolvedSecondaryAction
    }

    private var contextualAction: ResolvedAction? {
        guard resolvedPrimaryAction != nil else { return nil }
        return resolvedSecondaryAction
    }

    private func resolveAction(title: String?, handler: (() -> Void)?) -> ResolvedAction? {
        guard let title, let handler else { return nil }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        return (title: trimmedTitle, handler: handler)
    }

    public var body: some View {
        VStack(spacing: MarginTokens.Spacing.lg + 2) {
            ZStack {
                RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                    .fill(
                        showsFileDropTarget
                            ? palette.sidebarSelectionPill.color
                            : palette.cardBackground.color
                    )
                    .frame(width: 56, height: 56)
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                            .strokeBorder(
                                showsFileDropTarget
                                    ? palette.accent.withOpacity(0.55).color
                                    : palette.cardBorder.color,
                                lineWidth: MarginTokens.Stroke.hairline
                            )
                    )
                    .mn4Shadow(MarginTokens.Elevation.subtleControl(isDark: palette.isDark))

                MarginMN4Icon(illustrationKind, size: 24, lineWidth: 1.5)
                    .foregroundStyle(
                        showsFileDropTarget
                            ? palette.accent.color
                            : palette.secondaryText.color
                    )
            }
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: showsFileDropTarget)
            .accessibilityHidden(true)

            VStack(spacing: 5) {
                Text(preset.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(showsFileDropTarget ? "松开以导入文档" : preset.subtitle)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(palette.secondaryText.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            }

            if visibleAction != nil || contextualAction != nil {
                HStack(spacing: 10) {
                    if let action = visibleAction {
                        Button(action: action.handler) {
                            HStack(spacing: 6) {
                                if let iconKind = resolvedPrimaryIconKind {
                                    MarginMN4Icon(iconKind, size: 15, lineWidth: 1.5)
                                        .foregroundStyle(palette.accent.color)
                                }
                                Text(action.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(MN4EmptyStateOutlinedButtonStyle(palette: palette, prominent: true))
                    }

                    if let secondary = contextualAction {
                        Button(action: secondary.handler) {
                            Text(secondary.title)
                                .font(.system(size: 12.5, weight: .regular))
                                .lineLimit(1)
                        }
                        .buttonStyle(MN4EmptyStateOutlinedButtonStyle(palette: palette, prominent: false))
                    }
                }
                .padding(.top, 2)
            }

            if !preset.shortcutHints.isEmpty && !showsFileDropTarget {
                HStack(spacing: MarginTokens.Spacing.lg + 2) {
                    ForEach(Array(preset.shortcutHints.enumerated()), id: \.offset) { _, hint in
                        HStack(spacing: MarginTokens.Spacing.xs) {
                            MarginKbdBadgeView(hint.keys, palette: palette, compact: true)
                            Text(hint.label)
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                        }
                    }
                }
                .padding(.top, MarginTokens.Spacing.xxs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(MarginTokens.Spacing.section)
        .background(
            Group {
                if showsFileDropTarget {
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                        .strokeBorder(
                            palette.accent.withOpacity(0.55).color,
                            style: StrokeStyle(lineWidth: MarginTokens.Stroke.card, dash: [6, 4])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                                .fill(palette.sidebarSelectionPill.withOpacity(0.55).color)
                        )
                }
            }
        )
        .contentShape(Rectangle())
        .contextMenu {
            if let action = contextualAction {
                Button(action.title, action: action.handler)
            }
        }
        .modifier(MN4EmptyStateFileDropModifier(
            handler: onDropFileURLs,
            isTargeted: $isDropTargeted
        ))
    }
}

private struct MN4EmptyStateOutlinedButtonStyle: ButtonStyle {
    let palette: MarginThemePalette
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        MN4EmptyStateOutlinedButtonBody(
            configuration: configuration,
            palette: palette,
            prominent: prominent
        )
    }

    private struct MN4EmptyStateOutlinedButtonBody: View {
        let configuration: Configuration
        let palette: MarginThemePalette
        let prominent: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered: Bool = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7.0, style: .continuous)
            configuration.label
                .foregroundStyle(prominent ? palette.accent.color : palette.secondaryText.color)
                .padding(.horizontal, prominent ? 14 : 12)
                .frame(height: 30)
                .background(shape.fill(backgroundFill))
                .overlay(shape.strokeBorder(borderColor, lineWidth: MarginTokens.Stroke.hairline))
                .mn4Shadow(prominent ? MarginTokens.Elevation.subtleControl(isDark: palette.isDark) : .none)
                .contentShape(shape)
                .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.98 : 1.0)
                .animation(MarginMotion.resolve(MarginMotion.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
                .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
                .onHover { isHovered = $0 }
                .marginPointingHand()
        }

        private var backgroundFill: Color {
            if configuration.isPressed {
                return prominent ? palette.sidebarSelectionPill.color : palette.pressedFill.color
            }
            if isHovered {
                return prominent ? palette.accent.withOpacity(palette.isDark ? 0.22 : 0.15).color : palette.hoverFill.color
            }
            return prominent ? palette.sidebarSelectionPill.color : palette.cardBackground.color
        }

        private var borderColor: Color {
            if prominent {
                return palette.accent.withOpacity(isHovered ? 0.52 : 0.34).color
            }
            return isHovered ? palette.secondaryText.withOpacity(0.42).color : palette.cardBorder.color
        }
    }
}

// MARK: - Ordered File URL Collection

@MainActor
private final class MN4EmptyStateDropURLCollector {
    private let expectedCount: Int
    private var pendingCount: Int
    private var completedIndices: Set<Int> = []
    private var indexedURLs: [Int: URL] = [:]
    private var handler: (([URL]) -> Void)?

    init(expectedCount: Int, handler: @escaping ([URL]) -> Void) {
        self.expectedCount = expectedCount
        self.pendingCount = expectedCount
        self.handler = handler
    }

    func receive(_ url: URL?, at index: Int) {
        guard pendingCount > 0, index >= 0, index < expectedCount,
              completedIndices.insert(index).inserted else { return }

        if let url, url.isFileURL {
            indexedURLs[index] = url
        }
        pendingCount -= 1
        guard pendingCount == 0 else { return }

        let orderedURLs = indexedURLs.sorted { $0.key < $1.key }.map { $0.value }
        let completion = handler
        handler = nil
        indexedURLs.removeAll()
        completedIndices.removeAll()
        guard !orderedURLs.isEmpty else { return }
        completion?(orderedURLs)
    }
}

@MainActor
private struct MN4EmptyStateFileDropModifier: ViewModifier {
    let handler: (([URL]) -> Void)?
    @Binding var isTargeted: Bool

    func body(content: Content) -> some View {
        Group {
            if let handler {
                content.onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
                    Self.accept(providers, handler: handler)
                }
            } else {
                content
            }
        }
        .onChange(of: handler != nil) { _, acceptsFiles in
            if !acceptsFiles { isTargeted = false }
        }
        .onDisappear { isTargeted = false }
    }

    private static func accept(_ providers: [NSItemProvider], handler: @escaping ([URL]) -> Void) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }
        let collector = MN4EmptyStateDropURLCollector(
            expectedCount: fileProviders.count,
            handler: handler
        )

        for (index, provider) in fileProviders.enumerated() {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
                [collector, index] item, _ in
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else if let string = item as? String {
                    resolvedURL = string.hasPrefix("/")
                        ? URL(fileURLWithPath: string) : URL(string: string)
                } else {
                    resolvedURL = nil
                }
                Task { @MainActor [collector, index, resolvedURL] in
                    collector.receive(resolvedURL, at: index)
                }
            }
        }
        return true
    }
}
