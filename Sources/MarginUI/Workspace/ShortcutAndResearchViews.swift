import SwiftUI
import AppKit
import CoreServices
import Darwin
import WebKit
import MarginCore
import XmindCore

// MARK: - Self-Contained Window Reference Anchor (Decoupled from Sibling Workspace Files)

@MainActor
private final class ShortcutHUDWindowReference: ObservableObject {
    weak var window: NSWindow?
}

@MainActor
private struct ShortcutHUDWindowAnchor: NSViewRepresentable {
    let reference: ShortcutHUDWindowReference

    func makeNSView(context: Context) -> AnchorNSView {
        let view = AnchorNSView(frame: .zero)
        view.reference = reference
        return view
    }

    func updateNSView(_ nsView: AnchorNSView, context: Context) {
        nsView.reference = reference
        reference.window = nsView.window
    }

    final class AnchorNSView: NSView {
        weak var reference: ShortcutHUDWindowReference?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }
    }
}

// MARK: - Compact Shortcut Key Labels

private struct ShortcutHUDKeycapCluster: View {
    let rawKeys: String
    let palette: MarginThemePalette

    private var keySegments: [String] {
        rawKeys
            .components(separatedBy: " / ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(Array(keySegments.enumerated()), id: \.offset) { idx, segment in
                if idx > 0 {
                    Text("/")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.mutedText.color)
                }

                Text(segment)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(palette.subtleSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Keyboard Shortcut Guide

@MainActor
public struct ShortcutCheatSheetHUDView: View {
    @ObservedObject public var store: MarginWorkspaceStore

    @FocusState private var isFilterFocused: Bool
    @State private var filterQuery: String = ""
    @State private var selectedCategory: String = "全部"
    @State private var hoveredShortcutID: String? = nil
    @State private var escMonitor: Any? = nil
    @StateObject private var keyboardWindowReference = ShortcutHUDWindowReference()

    public init(store: MarginWorkspaceStore) {
        self.store = store
    }

    private struct RichShortcutSpec: Identifiable {
        let id: String
        let category: String
        let keys: String
        let title: String
        let detail: String
    }

    private static let allShortcuts: [RichShortcutSpec] = [
        // 主库与全局导航（严格对齐官方：文档 -> 学习集 -> 复习）
        .init(id: "nav.lib", category: "全局与导航", keys: "⌘1 / ⌘2 / ⌘3", title: "切换主库核心分区", detail: "切换文档、学习集和复习"),
        .init(id: "nav.new", category: "全局与导航", keys: "⌘N / ⇧⌘N", title: "新建学习集 / 文件夹", detail: "基于当前文档新建学习集，或创建多级分类文件夹"),
        .init(id: "nav.import", category: "全局与导航", keys: "⌘O", title: "导入文档或学习集备份", detail: "导入 PDF / EPUB / Markdown / 图片 / .marginnotes / .marginpkg"),
        .init(id: "nav.search", category: "全局与导航", keys: "⌘K / ⇧⌘F", title: "全局搜索文档与卡片", detail: "搜索文档、摘录、卡片和批注"),
        .init(id: "nav.hud", category: "全局与导航", keys: "⌘/", title: "快捷键指南面板", detail: "随时打开或关闭本快捷键速查浮层"),

        // 学习工作区与分屏
        .init(id: "ws.modes", category: "学习工作区", keys: "⌃1 ~ ⌃6", title: "学习视图与分屏切换", detail: "脑图分屏 / 纯阅读 / 纯脑图 / 文档+大纲 / 纯大纲 / 复习"),
        .init(id: "ws.bidoc", category: "学习工作区", keys: "⌥⌘S", title: "双文并排对照", detail: "并排对照精读当前学习集中的两篇关联文档"),
        .init(id: "ws.theme", category: "学习工作区", keys: "⇧⌘T", title: "切换 5 套界面主题", detail: ThemePreset.canonicalPickerOrder.map(\.canonicalShortTitle).joined(separator: " / ")),
        .init(id: "ws.drawer", category: "学习工作区", keys: "⌘0", title: "文档抽屉 / 脑图适应窗口", detail: "阅读时展开或收起文档抽屉；纯脑图时缩放适应全图"),
        .init(id: "ws.inspector", category: "学习工作区", keys: "⌥⌘I", title: "打开/关闭卡片编辑器", detail: "编辑卡片标题、合并摘录、填空遮罩、公式批注与 #标签"),
        .init(id: "ws.research", category: "学习工作区", keys: "⇧S / ⇧⌘D", title: "研究浏览器与词典侧栏", detail: "网页研究、系统词典、术语引用与全库关联"),
        .init(id: "ws.recall", category: "学习工作区", keys: "⇧Z / ⇧⌘M", title: "回忆模式（遮挡荧光笔）", detail: "遮盖文档高亮与卡片重点挖空进行主动回忆自测"),
        .init(id: "ws.page", category: "学习工作区", keys: "⌘G", title: "快速页码与书签跳转", detail: "输入目标页码一键定位并触发原文脉冲高亮"),
        .init(id: "ws.history", category: "学习工作区", keys: "⌘[ / ⌘]", title: "阅读位置后退 / 前进", detail: "跨页或跨文档回源跳转后一键返回原精读位置"),

        // 摘录与离线 OCR
        .init(id: "ex.quick", category: "摘录与 OCR", keys: "⌘E", title: "一键摘录并加入脑图", detail: "将当前选中文本或框选区域摘录并自动挂载到脑图"),
        .init(id: "ex.ocr", category: "摘录与 OCR", keys: "⇧⌘O", title: "识别框选文字", detail: "将框选区域的文字转为可编辑摘录"),
        .init(id: "ex.cloze", category: "摘录与 OCR", keys: "⇧⌘C", title: "划重点 / 设为填空", detail: "遮挡选中的重点，复习时逐项揭示"),

        // 脑图与大纲
        .init(id: "mm.sibling", category: "脑图与大纲", keys: "Return", title: "新建同级卡片", detail: "在当前选中脑图卡片或大纲行下方新建同级卡片"),
        .init(id: "mm.child", category: "脑图与大纲", keys: "Tab / ⌘Return", title: "新建子卡片 / 大纲缩进", detail: "脑图中创建子卡片，大纲视图中向右缩进一级"),
        .init(id: "mm.outdent", category: "脑图与大纲", keys: "⇧Tab", title: "大纲提升层级", detail: "将当前节点提升为父节点的同级兄弟节点"),
        .init(id: "mm.merge", category: "脑图与大纲", keys: "⌘M", title: "合并选中的多张卡片", detail: "保留全部原书摘录回源坐标、虚线分段与批注"),
        .init(id: "mm.focusbranch", category: "脑图与大纲", keys: "⇧⌘J", title: "聚焦分支 / 退出焦点", detail: "仅展示选中分支子树并在顶部面包屑条一键返回"),
        .init(id: "mm.frame", category: "脑图与大纲", keys: "⌥⌘G", title: "新建脑图总结外框", detail: "用彩色虚线圆角框聚合一组知识分支"),
        .init(id: "mm.jump", category: "脑图与大纲", keys: "⌘L", title: "卡片回源定位至原文", detail: "跳转至原文档对应页码与精确摘录高亮坐标"),
        .init(id: "mm.fold", category: "脑图与大纲", keys: "⌘.", title: "折叠 / 展开分支", detail: "收起或展开子树并在右侧端口显示子节点计数圆标"),

        // 间隔重复复习
        .init(id: "ws.genflash", category: "间隔重复复习", keys: "⇧⌘R", title: "加入复习卡片组", detail: "扫描当前学习集脑图与填空摘录同步至复习队列"),
        .init(id: "rv.flip", category: "间隔重复复习", keys: "Space / Tab", title: "显示答案 / 逐项揭示填空", detail: "全遮单显下按 Space 或 Tab 逐项揭示填空，全部揭示后翻面评分"),
        .init(id: "rv.rate", category: "间隔重复复习", keys: "1 / 2 / 3 / 4", title: "为复习卡片评分", detail: "1 重来 · 2 困难 · 3 良好 · 4 简单")
    ]

    private var categories: [String] {
        ["全部", "全局与导航", "学习工作区", "摘录与 OCR", "脑图与大纲", "间隔重复复习"]
    }

    private var filteredGroups: [(category: String, items: [RichShortcutSpec])] {
        let q = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cats = selectedCategory == "全部" ? Array(categories.dropFirst()) : [selectedCategory]
        return cats.compactMap { cat in
            let list = Self.allShortcuts.filter { item in
                guard item.category == cat else { return false }
                guard !q.isEmpty else { return true }
                return item.title.lowercased().contains(q)
                    || item.detail.lowercased().contains(q)
                    || item.keys.lowercased().contains(q)
            }
            return list.isEmpty ? nil : (cat, list)
        }
    }

    public var body: some View {
        let palette = store.palette
        let modalRadius = MarginTokens.Radius.modal

        GeometryReader { geo in
            let outerInset = MarginTokens.Spacing.xl
            let width = min(720, max(0, geo.size.width - outerInset * 2))
            let height = min(540, max(0, geo.size.height - outerInset * 2))
            let compactHeader = width < 560

            ZStack {
                // Balanced 5-theme backdrop scrim via Elevation token (zero raw white/black literal)
                MarginTokens.Elevation.popover(isDark: palette.isDark).color
                    .withOpacity(palette.isDark ? 0.54 : 0.24).color
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }

                VStack(spacing: 0) {
                    // Header Bar
                    VStack(spacing: MarginTokens.Spacing.sm) {
                        HStack(spacing: MarginTokens.Spacing.md) {
                            MarginMN4Icon(.commandKey, size: 18, lineWidth: 1.50)
                                .foregroundStyle(palette.secondaryText.color)

                            Text("快捷键")
                                .font(MarginTokens.Typography.toolbarItem(selected: true))
                                .foregroundStyle(palette.primaryText.color)

                            Spacer(minLength: MarginTokens.Spacing.sm)

                            if !compactHeader {
                                shortcutFilterField(palette: palette)
                                    .frame(width: MarginTokens.librarySearchFieldWidth)
                            }

                            Button(action: dismiss) {
                                MarginMN4Icon(.closeCross, size: 13.5, lineWidth: 1.50)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(WorkspaceToolbarButtonStyle(
                                palette: palette,
                                cornerRadius: MarginTokens.Radius.control,
                                horizontalPadding: 0,
                                height: 28
                            ))
                            .help("关闭快捷键指南 (Esc)")
                        }

                        if compactHeader {
                            shortcutFilterField(palette: palette)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.xl)
                    .padding(.vertical, MarginTokens.Spacing.md)
                    .background(palette.toolbarBackground.color)

                    WorkspaceHairline(.horizontal, palette: palette)

                    // Category Filter Strip
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: MarginTokens.Spacing.xs) {
                            ForEach(categories, id: \.self) { cat in
                                let sel = (selectedCategory == cat)
                                Button {
                                    withAnimation(WorkspaceMotion.microHover) {
                                        selectedCategory = cat
                                    }
                                } label: {
                                    Text(cat)
                                        .font(MarginTokens.Typography.subbarTitle.weight(sel ? .semibold : .medium))
                                }
                                .buttonStyle(WorkspaceToolbarButtonStyle(
                                    isSelected: sel,
                                    palette: palette,
                                    cornerRadius: MarginTokens.Radius.control,
                                    horizontalPadding: MarginTokens.Spacing.sm + 2,
                                    height: 25
                                ))
                            }
                        }
                        .padding(.horizontal, MarginTokens.Spacing.xl)
                        .padding(.vertical, MarginTokens.Spacing.sm)
                    }
                    .background(palette.sidebarBackground.color)

                    WorkspaceHairline(.horizontal, palette: palette)

                    // Plain reference rows; the guide does not imitate an unevidenced official modal.
                    ScrollView {
                        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xl) {
                            if filteredGroups.isEmpty {
                                VStack(spacing: MarginTokens.Spacing.sm) {
                                    MarginMN4Icon(.search, size: 22, lineWidth: 1.50)
                                        .foregroundStyle(palette.mutedText.color)
                                    Text("未找到匹配的快捷键")
                                        .font(MarginTokens.Typography.cardTitle)
                                        .foregroundStyle(palette.primaryText.color)
                                    Text("可尝试输入功能名称（如“摘录”、“折叠”）或按键符号")
                                        .font(MarginTokens.Typography.caption)
                                        .foregroundStyle(palette.mutedText.color)
                                    Button("重置筛选") {
                                        filterQuery = ""
                                        selectedCategory = "全部"
                                        isFilterFocused = true
                                    }
                                    .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, MarginTokens.Spacing.section * 1.5)
                            }

                            ForEach(filteredGroups, id: \.category) { group in
                                VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                                    HStack(spacing: MarginTokens.Spacing.xs) {
                                        Text(group.category)
                                            .font(MarginTokens.Typography.sectionHeader)
                                            .foregroundStyle(palette.secondaryText.color)
                                        Spacer()
                                        Text("\(group.items.count)")
                                            .font(MarginTokens.Typography.microNumeric)
                                            .foregroundStyle(palette.mutedText.color)
                                    }

                                    LazyVStack(spacing: 0) {
                                        ForEach(group.items) { spec in
                                            let isHovered = (hoveredShortcutID == spec.id)
                                            HStack(spacing: MarginTokens.Spacing.md) {
                                                VStack(alignment: .leading, spacing: 2.5) {
                                                    Text(spec.title)
                                                        .font(MarginTokens.Typography.shelfItemTitle.weight(.semibold))
                                                        .foregroundStyle(palette.primaryText.color)
                                                        .lineLimit(1)
                                                    Text(spec.detail)
                                                        .font(MarginTokens.Typography.caption)
                                                        .foregroundStyle(palette.secondaryText.color)
                                                        .lineLimit(2)
                                                }
                                                Spacer(minLength: MarginTokens.Spacing.xs)
                                                ShortcutHUDKeycapCluster(rawKeys: spec.keys, palette: palette)
                                            }
                                            .padding(.horizontal, MarginTokens.Spacing.sm)
                                            .padding(.vertical, MarginTokens.Spacing.sm)
                                            .background((isHovered ? palette.hoverFill : palette.cardBackground).color)
                                            .overlay(alignment: .bottom) {
                                                WorkspaceHairline(.horizontal, palette: palette)
                                            }
                                            .onHover { hovering in
                                                hoveredShortcutID = hovering ? spec.id : (hoveredShortcutID == spec.id ? nil : hoveredShortcutID)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(MarginTokens.Spacing.xl)
                        .padding(.bottom, 16)
                    }
                    .overlay(alignment: .bottom) {
                        LinearGradient(
                            stops: [
                                .init(color: palette.cardBackground.color.opacity(0.0), location: 0.0),
                                .init(color: palette.cardBackground.color.opacity(0.72), location: 0.55),
                                .init(color: palette.cardBackground.color, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 24)
                        .allowsHitTesting(false)
                    }
                    .background(palette.cardBackground.color)

                    WorkspaceHairline(.horizontal, palette: palette)

                    // Subtle Footer Hint Bar (Matches OmniSearch Footer Parity)
                    HStack(spacing: MarginTokens.Spacing.lg) {
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            WorkspaceKeycapBadge("⌘/", palette: palette, compact: true)
                            Text("随时呼出或收起")
                        }
                        HStack(spacing: MarginTokens.Spacing.xxs) {
                            WorkspaceKeycapBadge("ESC", palette: palette, compact: true)
                            Text("关闭面板")
                        }
                        Spacer()
                        Text("\(Self.allShortcuts.count) 项")
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                    }
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(.horizontal, MarginTokens.Spacing.xl)
                    .frame(height: 30)
                    .background(palette.toolbarBackground.color)
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: modalRadius, style: .continuous))
                .background(
                    RoundedRectangle(cornerRadius: modalRadius, style: .continuous)
                        .fill(palette.cardElevatedBackground.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: modalRadius, style: .continuous)
                        .strokeBorder(
                            palette.cardBorder.withOpacity(palette.isDark ? 0.90 : 0.85).color,
                            lineWidth: MarginTokens.Stroke.hairline
                        )
                )
                .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .background(
            ShortcutHUDWindowAnchor(reference: keyboardWindowReference)
                .frame(width: 0, height: 0)
        )
        .zIndex(130)
        .onAppear {
            DispatchQueue.main.async {
                if store.isShortcutHUDPresented, !store.isOmniSearchPresented,
                   keyboardWindowReference.window?.isKeyWindow == true {
                    isFilterFocused = true
                }
            }
            guard escMonitor == nil else { return }
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard store.isShortcutHUDPresented,
                      !store.isOmniSearchPresented,
                      let ownerWindow = keyboardWindowReference.window,
                      event.window === ownerWindow,
                      ownerWindow.isKeyWindow,
                      ownerWindow.attachedSheet == nil,
                      NSApp.modalWindow == nil else {
                    return event
                }
                if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
                    return event
                }
                let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if event.keyCode == 53, flags.isEmpty {
                    dismiss()
                    return nil
                }
                return event
            }
        }
        .onDisappear {
            isFilterFocused = false
            if let monitor = escMonitor {
                NSEvent.removeMonitor(monitor)
                escMonitor = nil
            }
        }
    }

    private func shortcutFilterField(palette: MarginThemePalette) -> some View {
        HStack(spacing: MarginTokens.Spacing.xs) {
            MarginMN4Icon(.search, size: 14.5, lineWidth: 1.50)
                .foregroundStyle(isFilterFocused ? palette.accent.color : palette.mutedText.color)
            TextField(
                "",
                text: $filterQuery,
                prompt: Text("搜索快捷键…").foregroundStyle(palette.mutedText.color)
            )
            .textFieldStyle(.plain)
            .font(MarginTokens.Typography.cardBody)
            .foregroundStyle(palette.primaryText.color)
            .focused($isFilterFocused)

            if !filterQuery.isEmpty {
                Button {
                    filterQuery = ""
                } label: {
                    MarginMN4Icon(.closeCross, size: 10.5, lineWidth: 1.50)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
                .help("清空搜索")
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(palette.subtleSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .strokeBorder(
                    isFilterFocused ? palette.accent.color : palette.divider.color,
                    lineWidth: MarginTokens.Stroke.hairline
                )
        )
    }

    private func dismiss() {
        isFilterFocused = false
        if let monitor = escMonitor {
            NSEvent.removeMonitor(monitor)
            escMonitor = nil
        }
        store.isShortcutHUDPresented = false
    }
}

// MARK: - Research Browser

private enum ResearchSearchProvider: String, CaseIterable, Identifiable {
    case video, dictionary, text, academic, questions, images, translation, pdf

    var id: String { rawValue }

    var title: String {
        switch self {
        case .video: return "视频"
        case .dictionary: return "字典"
        case .text: return "文本"
        case .academic: return "学术"
        case .questions: return "问答"
        case .images: return "图片"
        case .translation: return "翻译"
        case .pdf: return "PDF"
        }
    }

    var defaultTemplate: String {
        switch self {
        case .video: return "https://search.bilibili.com/all?keyword=%s"
        case .dictionary: return "https://www.youdao.com/result?word=%s&lang=en"
        case .text: return "https://www.bing.com/search?q=%s"
        case .academic: return "https://scholar.google.com/scholar?q=%s"
        case .questions: return "https://www.zhihu.com/search?type=content&q=%s"
        case .images: return "https://www.bing.com/images/search?q=%s"
        case .translation: return "https://translate.google.com/?sl=auto&tl=zh-CN&text=%s&op=translate"
        case .pdf: return "https://www.bing.com/search?q=%s%20filetype%3Apdf"
        }
    }

    var preferenceKey: String { "research.browser.template." + rawValue }

    func searchURL(for query: String, template: String) -> URL? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, template.contains("%s"),
              let encoded = term.addingPercentEncoding(
                withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
              ),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: encoded)),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return url
    }
}

@MainActor
private final class ResearchBrowserSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    typealias NavigationCompletion = @MainActor (Bool, String) -> Void

    @Published private(set) var hasPage = false
    @Published private(set) var hasCompletedPage = false
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var pageTitle = ""
    @Published private(set) var currentURL: URL?
    @Published private(set) var errorMessage: String?

    private(set) var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    private var currentNavigation: WKNavigation?
    private var lastRequestedURL: URL?
    private var navigationRevision: UInt64 = 0
    private var pendingNavigation: WKNavigation?
    private var navigationCompletion: NavigationCompletion?
    private let retiredNavigations = NSHashTable<WKNavigation>(
        options: [.weakMemory, .objectPointerPersonality], capacity: 0
    )

    // A bare drawer, local lookup, or snapshot does not even create a web view.
    func load(_ url: URL, completion: NavigationCompletion? = nil) {
        let view = makeWebViewIfNeeded()
        hasPage = true
        lastRequestedURL = url
        startNavigation(completion: completion) { view.load(URLRequest(url: url)) }
    }

    private func startNavigation(
        completion: NavigationCompletion?,
        perform: () -> WKNavigation?
    ) {
        retireCurrentNavigation()
        finishPendingNavigation(success: false, message: "网页导航已被新的操作替代。")
        hasCompletedPage = false
        errorMessage = nil
        navigationCompletion = completion
        navigationRevision &+= 1
        let navigation = perform()
        if let navigation { retiredNavigations.remove(navigation) }
        currentNavigation = navigation
        pendingNavigation = navigation
        if navigation == nil {
            errorMessage = "网页导航无法开始。"
            finishPendingNavigation(success: false, message: "网页导航无法开始。")
        }
        synchronize()
    }

    private func retireCurrentNavigation() {
        if let currentNavigation { retiredNavigations.add(currentNavigation) }
        if let pendingNavigation { retiredNavigations.add(pendingNavigation) }
    }

    private func isRetired(_ navigation: WKNavigation?) -> Bool {
        guard let navigation else { return false }
        return retiredNavigations.contains(navigation)
    }

    private func finishPendingNavigation(success: Bool, message: String) {
        let completion = navigationCompletion
        navigationCompletion = nil
        pendingNavigation = nil
        completion?(success, message)
    }

    private func finishNavigation(_ navigation: WKNavigation?, success: Bool, message: String) {
        guard let expected = pendingNavigation, let navigation, expected === navigation else { return }
        finishPendingNavigation(success: success, message: message)
    }

    private func makeWebViewIfNeeded() -> WKWebView {
        if let webView { return webView }
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        webView = view

        observations = [
            view.observe(\.canGoBack) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.synchronize() }
            },
            view.observe(\.canGoForward) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.synchronize() }
            },
            view.observe(\.isLoading) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.synchronize() }
            },
            view.observe(\.title) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.synchronize() }
            },
            view.observe(\.url) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.synchronize() }
            }
        ]
        return view
    }

    func goBack(completion: NavigationCompletion? = nil) {
        guard let webView, webView.canGoBack else {
            completion?(false, "没有可返回的网页。")
            return
        }
        startNavigation(completion: completion) { webView.goBack() }
    }

    func goForward(completion: NavigationCompletion? = nil) {
        guard let webView, webView.canGoForward else {
            completion?(false, "没有可前往的网页。")
            return
        }
        startNavigation(completion: completion) { webView.goForward() }
    }

    func reload(completion: NavigationCompletion? = nil) {
        guard let webView, hasPage else {
            completion?(false, "尚未打开网页。")
            return
        }
        if let lastRequestedURL, webView.url == nil || errorMessage != nil {
            load(lastRequestedURL, completion: completion)
        } else {
            startNavigation(completion: completion) { webView.reload() }
        }
    }

    func reloadOrStop() {
        if webView?.isLoading == true { stopLoading() }
        else { reload() }
    }

    func stopLoading() {
        retireCurrentNavigation()
        webView?.stopLoading()
        finishPendingNavigation(success: false, message: "网页载入已停止。")
        synchronize()
    }

    func capturePDF() async throws -> (data: Data, title: String) {
        guard let webView, hasCompletedPage, webView.url != nil, !webView.isLoading else {
            throw NSError(
                domain: "AexusResearchBrowser",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "请先打开网页并等待加载完成。"]
            )
        }
        let revision = navigationRevision
        let sourceURL = webView.url
        let title = webView.title ?? ""
        let data = try await webView.pdf(configuration: WKPDFConfiguration())
        guard revision == navigationRevision, sourceURL == webView.url else {
            throw NSError(domain: "AexusResearchBrowser", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "保存期间网页已切换，请重试。"])
        }
        return (data, title)
    }

    private func synchronize() {
        guard let webView else { return }
        if canGoBack != webView.canGoBack { canGoBack = webView.canGoBack }
        if canGoForward != webView.canGoForward { canGoForward = webView.canGoForward }
        if isLoading != webView.isLoading { isLoading = webView.isLoading }
        let title = webView.title ?? ""
        if pageTitle != title { pageTitle = title }
        if currentURL != webView.url { currentURL = webView.url }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !isRetired(navigation) else { return }
        if let currentNavigation, let navigation, currentNavigation !== navigation {
            retiredNavigations.add(currentNavigation)
        }
        if let expected = pendingNavigation, let navigation, expected !== navigation {
            retiredNavigations.add(expected)
            finishPendingNavigation(success: false, message: "网页导航已切换。")
        }
        hasCompletedPage = false
        navigationRevision &+= 1
        currentNavigation = navigation
        errorMessage = nil
        synchronize()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !isRetired(navigation) else { return }
        if let currentNavigation, let navigation, currentNavigation !== navigation { return }
        lastRequestedURL = webView.url
        synchronize()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isRetired(navigation) else { return }
        if let currentNavigation, let navigation, currentNavigation !== navigation { return }
        hasCompletedPage = hasPage && webView.url != nil
        synchronize()
        finishNavigation(navigation, success: true, message: "网页已载入。")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        recordFailure(error, navigation: navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        recordFailure(error, navigation: navigation)
    }

    private func recordFailure(_ error: Error, navigation: WKNavigation?) {
        guard !isRetired(navigation) else { return }
        if let currentNavigation, let navigation, currentNavigation !== navigation { return }
        synchronize()
        hasCompletedPage = false
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled {
            finishNavigation(navigation, success: false, message: "网页载入已取消。")
            return
        }
        if let failedURL = failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
            lastRequestedURL = failedURL
        }
        errorMessage = error.localizedDescription
        finishNavigation(navigation, success: false, message: error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        retireCurrentNavigation()
        hasCompletedPage = false
        synchronize()
        errorMessage = "网页内容进程已退出，请重新载入。"
        finishPendingNavigation(success: false, message: "网页内容进程已退出。")
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            lastRequestedURL = navigationAction.request.url
            startNavigation(completion: nil) { webView.load(navigationAction.request) }
        }
        return nil
    }
}

@MainActor
private struct ResearchBrowserWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

// MARK: - Research: Browser, Local References and Dictionary

private struct ResearchLocalLookupResult: Sendable {
    var definition = ""
    var hits: [SearchHit] = []
    var titleMatches: [(node: MindMapNode, pageIndex: Int, snippet: String, keyword: String)] = []
    var queryError: String?
    var titleError: String?
    var highlightTerms: [String] = []
}

@MainActor
public struct ResearchReferenceDrawerView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @State private var queryTerm: String = ""
    @State private var activeTab: Int = 0
    @State private var dictionaryDefinition: String = ""
    @State private var crossHits: [SearchHit] = []
    @State private var titleLinkMatches: [(node: MindMapNode, pageIndex: Int, snippet: String, keyword: String)] = []
    @State private var lookupTask: Task<Void, Never>? = nil
    @State private var isLookingUp: Bool = false
    @State private var lookupError: String?
    @State private var titleLookupError: String?
    @State private var crossHitHighlightTerms: [String] = []
    @State private var hoveredMatchIndex: Int? = nil
    @State private var hoveredHitID: String? = nil
    @StateObject private var browser = ResearchBrowserSession()
    @State private var selectedProvider: ResearchSearchProvider = .text
    @State private var engineTemplates: [String: String] = [:]
    @State private var isQueryLocked = false
    @State private var queryHistory: [String] = []
    @State private var historyIndex = -1
    @State private var isSavingPage = false
    @State private var isEngineSettingsPresented = false
    @State private var engineTemplateDraft = ""
    @State private var engineTemplateError: String?
    @State private var editingProvider: ResearchSearchProvider = .text
    @State private var didRestoreQueryState = false
    @State private var lastBrowserCommandID: UUID?
    @State private var browserCommandTask: Task<Void, Never>?
    @State private var browserCommandTaskID: UUID?

    public init(store: MarginWorkspaceStore) {
        self.store = store
    }

    private var focusedCardQuery: String? {
        guard let focusedID = store.focusedNodeID,
              let node = store.nodes.first(where: { $0.id == focusedID }) else { return nil }
        let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    public var body: some View {
        let palette = store.palette

        VStack(spacing: 0) {
            // Drawer Header (Shared subbar height including 0.5pt bottom hairline)
            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("研究")
                    .font(MarginTokens.Typography.cardBody.weight(.semibold))
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Button {
                    withAnimation(WorkspaceMotion.panelSpring) {
                        store.isResearchDrawerOpen = false
                    }
                } label: {
                    MarginMN4Icon(.closeCross, size: 13.5, lineWidth: 1.50)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(WorkspaceToolbarButtonStyle(
                    palette: palette,
                    cornerRadius: MarginTokens.Radius.control,
                    horizontalPadding: 0,
                    height: 24
                ))
                .help("关闭研究侧栏")
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: MarginTokens.mindMapSubToolbarHeight)
            .background(palette.mindMapSubbarBackground.color)
            .overlay(alignment: .bottom) {
                WorkspaceHairline(.horizontal, palette: palette)
            }

            // Search / Term Input + Sync from Focused Card
            VStack(spacing: MarginTokens.Spacing.sm) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.search, size: 14.0, lineWidth: 1.50)
                            .foregroundStyle(palette.mutedText.color)
                        TextField(
                            "",
                            text: $queryTerm,
                            prompt: Text("搜索词条…").foregroundStyle(palette.mutedText.color)
                        )
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.primaryText.color)
                        .onSubmit { submitQuery() }

                        if !queryTerm.isEmpty {
                            Button {
                                queryTerm = ""
                            } label: {
                                MarginMN4Icon(.closeCross, size: 10.5, lineWidth: 1.50)
                                    .foregroundStyle(palette.mutedText.color)
                                    .frame(width: 16, height: 16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .workspacePointingHand()
                            .help("清空查询词")
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(palette.subtleSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                    )

                    Button {
                        syncFromFocusedCard(force: true)
                    } label: {
                        MarginMN4Icon(.refresh, size: 15.0, lineWidth: 1.50)
                    }
                    .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: MarginTokens.Spacing.xs, height: 28))
                    .disabled(focusedCardQuery == nil)
                    .help("使用选中卡片的标题")

                    Button { submitQuery() } label: {
                        MarginMN4Icon(.search, size: 15, lineWidth: 1.50)
                    }
                    .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: MarginTokens.Spacing.xs, height: 28))
                    .disabled(queryTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("搜索 (Return)")
                }

                HStack(spacing: MarginTokens.Spacing.xxs) {
                    MN4SegmentedModeControl(
                        items: [
                            MN4SegmentedItem(id: 0, title: "关联内容"),
                            MN4SegmentedItem(id: 1, title: "词典"),
                            MN4SegmentedItem(id: 2, title: "浏览器")
                        ],
                        selection: activeTab,
                        palette: palette
                    ) { tab in
                        activeTab = tab
                        if tab == 2 && !browser.hasPage { searchBrowser() }
                    }
                }
            }
            .padding(MarginTokens.Spacing.md)
            .background(palette.sidebarBackground.color)

            WorkspaceHairline(.horizontal, palette: palette)

            if activeTab == 0 {
                crossReferenceAndTitleLinksBody(palette: palette)
            } else if activeTab == 1 {
                offlineDictionaryBody(palette: palette)
            } else {
                researchBrowserBody(palette: palette)
            }

            WorkspaceHairline(.horizontal, palette: palette)
            researchNavigationBar(palette: palette)
        }
        .background(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onAppear {
            restoreBrowserPreferences()
            restoreQueryState()
            if !consumeResearchQueryRequest() { syncFromFocusedCard() }
            consumeBrowserCommandRequest()
        }
        .onDisappear {
            persistQueryState()
            cancelBrowserCommandTask()
            lookupTask?.cancel()
            lookupTask = nil
            isLookingUp = false
            browser.stopLoading()
        }
        .onChange(of: store.focusedNodeID) { _, _ in
            syncFromFocusedCard()
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            syncFromFocusedCard()
        }
        .onChange(of: store.activeDocument?.id) { _, _ in
            titleLinkMatches = []
            refreshLookup()
        }
        .onChange(of: queryTerm) { _, _ in
            scheduleDebouncedLookup()
        }
        .onChange(of: store.contentMutationRevision) { _, _ in
            scheduleDebouncedLookup()
        }
        .onChange(of: store.researchQueryRequest?.id) { _, _ in
            restoreBrowserPreferences()
            consumeResearchQueryRequest()
        }
        .onChange(of: store.researchSettingsRevision) { _, _ in
            restoreBrowserPreferences()
        }
        .onChange(of: store.researchBrowserCommandRequest?.id) { _, _ in
            consumeBrowserCommandRequest()
        }
        .sheet(isPresented: $isEngineSettingsPresented) {
            researchEngineSettings
        }
    }

    @ViewBuilder
    private func crossReferenceAndTitleLinksBody(palette: MarginThemePalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xl) {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.mindMapCrossLinkArc, size: 14.5, lineWidth: 1.50)
                            .foregroundStyle(palette.secondaryText.color)
                        Text("文档中的引用")
                            .font(MarginTokens.Typography.subbarTitle.weight(.semibold))
                            .foregroundStyle(palette.primaryText.color)
                        Spacer()
                        Text("\(titleLinkMatches.count)")
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                    }

                    if let titleLookupError {
                        Text("引用查询未完成：\(titleLookupError)")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .textSelection(.enabled)
                    }

                    if titleLinkMatches.isEmpty && titleLookupError == nil {
                        Text(isLookingUp ? "正在查找…" : "当前文档中暂无卡片标题的其他引用。")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                            .padding(.vertical, MarginTokens.Spacing.xxs)
                    } else {
                        ForEach(Array(titleLinkMatches.enumerated()), id: \.offset) { mIdx, match in
                            let isHovered = (hoveredMatchIndex == mIdx)
                            Button {
                                if let docID = store.activeDocument?.id {
                                    store.recordReadingJump(fromDocID: docID, fromPage: store.activePageIndex)
                                    mn4RevealDocumentPane(in: store)
                                    store.updateDocumentProgress(documentID: docID, pageIndex: match.pageIndex)
                                    store.latestPulseJump = PulseJumpRequest(
                                        studySetID: store.activeStudySet?.id,
                                        documentID: docID,
                                        pageIndex: match.pageIndex,
                                        nodeID: match.node.id,
                                        searchKeyword: match.keyword.isEmpty ? nil : match.keyword
                                    )
                                }
                            } label: {
                                HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(MarginTokens.swatch(match.node.colorIndex).borderStroke(isDark: palette.isDark).color)
                                        .frame(width: 3)
                                        .padding(.vertical, 2)

                                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                                        HStack {
                                            Text(ClozeMarkupProjection.strip(match.node.title))
                                                .font(MarginTokens.Typography.subbarTitle.weight(.semibold))
                                                .foregroundStyle(palette.primaryText.color)
                                                .lineLimit(1)
                                            Spacer()
                                            Text("P.\(match.pageIndex + 1)")
                                                .font(MarginTokens.Typography.microNumeric)
                                                .foregroundStyle(isHovered ? palette.accent.color : palette.mutedText.color)
                                        }
                                        GlobalOmniSearchOverlayView.highlightedText(from: match.snippet, palette: palette)
                                            .font(MarginTokens.Typography.caption)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(MarginTokens.Spacing.sm)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background((isHovered ? palette.hoverFill : palette.cardBackground).color)
                                .overlay(alignment: .bottom) {
                                    WorkspaceHairline(.horizontal, palette: palette)
                                }
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                hoveredMatchIndex = hovering ? mIdx : (hoveredMatchIndex == mIdx ? nil : hoveredMatchIndex)
                            }
                            .workspacePointingHand()
                        }
                    }
                }

                WorkspaceHairline(.horizontal, palette: palette)

                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.mindMapCrossLinkArc, size: 14.5, lineWidth: 1.50)
                            .foregroundStyle(palette.secondaryText.color)
                        Text("相关内容 (\(crossHits.count))")
                            .font(MarginTokens.Typography.subbarTitle.weight(.semibold))
                            .foregroundStyle(palette.primaryText.color)
                    }

                    if let lookupError {
                        Text("关联内容查询失败：\(lookupError)")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .textSelection(.enabled)
                    }

                    if crossHits.isEmpty && lookupError == nil {
                        Text(isLookingUp ? "正在查找…" : (queryTerm.isEmpty ? "输入关键词，或选中卡片查询。" : "没有找到相关内容。"))
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                            .padding(.vertical, MarginTokens.Spacing.xxs)
                    } else {
                        ForEach(crossHits) { hit in
                            let isHovered = (hoveredHitID == hit.id)
                            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                                HStack {
                                    Text(hit.kind.displayTitle)
                                        .font(MarginTokens.Typography.microNumeric.weight(.semibold))
                                        .foregroundStyle(palette.secondaryText.color)

                                    Text(hit.title)
                                        .font(MarginTokens.Typography.subbarTitle.weight(.semibold))
                                        .foregroundStyle(palette.primaryText.color)
                                        .lineLimit(1)
                                    Spacer()
                                    if let badge = GlobalOmniSearchOverlayView.formatPageBadge(hit.pageIndex) {
                                        Text(badge)
                                            .font(MarginTokens.Typography.microNumeric)
                                            .foregroundStyle(palette.mutedText.color)
                                    }
                                }

                                GlobalOmniSearchOverlayView.highlightedText(from: hit.snippet, palette: palette)
                                    .font(MarginTokens.Typography.caption)
                                    .lineLimit(2)

                                HStack(spacing: MarginTokens.Spacing.xs) {
                                    Button("打开") {
                                        jumpToHit(hit)
                                    }
                                    .font(MarginTokens.Typography.caption.weight(.medium))
                                    .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: MarginTokens.Spacing.xs, height: 22))

                                    if hit.kind == .mindMapNode,
                                       let focusID = store.focusedNodeID,
                                       focusID != hit.entityID,
                                       hit.studySetID == store.activeStudySet?.id {
                                        let isLinked = hasCrossLink(between: focusID, and: hit.entityID)
                                        Button(isLinked ? "已关联" : "关联") {
                                            linkFocusedCard(to: hit.entityID)
                                        }
                                        .font(MarginTokens.Typography.caption.weight(.medium))
                                        .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: MarginTokens.Spacing.xs, height: 22))
                                        .disabled(isLinked)
                                        .help(isLinked ? "两张卡片已有双向关联" : "与选中卡片建立关联线")
                                    }
                                }
                            }
                            .padding(MarginTokens.Spacing.sm)
                            .background((isHovered ? palette.hoverFill : palette.cardBackground).color)
                            .overlay(alignment: .bottom) {
                                WorkspaceHairline(.horizontal, palette: palette)
                            }
                            .onHover { hovering in
                                hoveredHitID = hovering ? hit.id : (hoveredHitID == hit.id ? nil : hoveredHitID)
                            }
                        }
                    }
                }
            }
            .padding(MarginTokens.Spacing.md)
        }
    }

    @ViewBuilder
    private func offlineDictionaryBody(palette: MarginThemePalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.libraryGuide, size: 14.5, lineWidth: 1.50)
                            .foregroundStyle(palette.secondaryText.color)
                        Text("词典释义")
                            .font(MarginTokens.Typography.subbarTitle.weight(.semibold))
                            .foregroundStyle(palette.primaryText.color)
                    }

                    if dictionaryDefinition.isEmpty {
                        Text(isLookingUp ? "正在查询本地词典…" : (queryTerm.isEmpty ? "输入中英文词汇即可查询系统词典。" : "本地系统词典未收录「\(queryTerm)」，可尝试更短的词条或查看全库关联。"))
                            .font(MarginTokens.Typography.subbarTitle)
                            .foregroundStyle(palette.mutedText.color)
                            .padding(MarginTokens.Spacing.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                palette.subtleSurface.withOpacity(palette.isDark ? 0.70 : 0.55).color,
                                in: RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                            )
                    } else {
                        Text(dictionaryDefinition)
                            .font(MarginTokens.Typography.cardBody)
                            .foregroundStyle(palette.primaryText.color)
                            .lineSpacing(MarginTokens.Spacing.xxs + 1)
                            .textSelection(.enabled)
                            .padding(MarginTokens.Spacing.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                palette.cardBackground.color,
                                in: RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                            )

                        if let focusedID = store.focusedNodeID,
                           store.nodes.contains(where: { $0.id == focusedID }) {
                            Button {
                                appendDefinitionToFocusedCard()
                            } label: {
                                HStack(spacing: MarginTokens.Spacing.xs) {
                                    MarginMN4Icon(.excerptCommentBubble, size: 14.5, lineWidth: 1.50)
                                    Text("添加到卡片批注")
                                        .font(MarginTokens.Typography.subbarTitle.weight(.medium))
                                }
                            }
                            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: MarginTokens.Spacing.sm, height: 26))
                        }
                    }
                }
            }
            .padding(MarginTokens.Spacing.md)
        }
    }

    private func researchBrowserBody(palette: MarginThemePalette) -> some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                ForEach(ResearchSearchProvider.allCases) { provider in
                    Button {
                        do {
                            try store.setResearchPreference("research.browser.provider", value: provider.rawValue)
                            selectedProvider = provider
                            searchBrowser()
                        } catch {
                            store.showToast("搜索引擎设置失败：\(error.localizedDescription)")
                        }
                    } label: {
                        Text(provider.title)
                            .font(MarginTokens.Typography.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(WorkspaceToolbarButtonStyle(
                        isSelected: selectedProvider == provider, palette: palette,
                        horizontalPadding: 4, height: 25
                    ))
                    .help("\(provider.title)搜索")
                }
            }
            .padding(MarginTokens.Spacing.sm)
            .background(palette.sidebarBackground.color)

            HStack(spacing: MarginTokens.Spacing.xs) {
                if browser.isLoading {
                    ProgressView().controlSize(.small)
                }
                Text(browser.pageTitle.isEmpty ? (browser.currentURL?.host ?? "研究浏览器") : browser.pageTitle)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
                    .help(browser.currentURL?.absoluteString ?? "输入关键词或网址后搜索")
                Spacer(minLength: 0)
                Button { browser.reloadOrStop() } label: {
                    MarginMN4Icon(browser.isLoading ? .closeCross : .refresh, size: 14, lineWidth: 1.5)
                }
                .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 4, height: 26))
                .disabled(!browser.hasPage)
                .help(browser.isLoading ? "停止载入" : "重新载入")

                MN4CustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 200,
                    sections: {
                        [
                            MN4PopoverMenuSection(id: "web", items: [
                                MN4PopoverMenuItem(
                                    id: "copy-url",
                                    title: "复制网页地址",
                                    iconKind: .copyClip,
                                    isDisabled: browser.currentURL == nil
                                ) {
                                    guard let url = browser.currentURL else { return }
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                },
                                MN4PopoverMenuItem(
                                    id: "save-pdf",
                                    title: isSavingPage ? "正在保存网页…" : "保存网页为 PDF",
                                    iconKind: .importDocument,
                                    isDisabled: !browser.hasCompletedPage || browser.isLoading || isSavingPage || browser.errorMessage != nil
                                ) { saveWebPagePDF() }
                            ]),
                            MN4PopoverMenuSection(id: "engine", items: [
                                MN4PopoverMenuItem(
                                    id: "engine-settings",
                                    title: "设置\(selectedProvider.title)搜索引擎…",
                                    iconKind: .librarySettings
                                ) {
                                    editingProvider = selectedProvider
                                    engineTemplateDraft = template(for: selectedProvider)
                                    engineTemplateError = nil
                                    isEngineSettingsPresented = true
                                }
                            ])
                        ]
                    }
                ) {
                    MarginMN4Icon(.ellipsis, size: 15, lineWidth: 1.5)
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 24, height: 26)
                }
                .fixedSize()
                .help("网页与搜索引擎操作")
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 34)
            .background(palette.toolbarBackground.color)

            if let error = browser.errorMessage {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    Text("网页未能载入")
                        .font(MarginTokens.Typography.subbarTitle.weight(.semibold))
                    Text(error)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .textSelection(.enabled)
                    Button("重试") { browser.reloadOrStop() }
                        .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, height: 24))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(MarginTokens.Spacing.md)
                .background(palette.subtleSurface.color)
            }

            if browser.hasPage, let webView = browser.webView {
                ResearchBrowserWebView(webView: webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: MarginTokens.Spacing.sm) {
                    MarginMN4Icon(.search, size: 25, lineWidth: 1.5)
                        .foregroundStyle(palette.mutedText.color)
                    Text("搜索与阅读并行")
                        .font(MarginTokens.Typography.subbarTitle.weight(.semibold))
                    Text("输入关键词或网址，选择研究工具后搜索。")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .multilineTextAlignment(.center)
                }
                .padding(MarginTokens.Spacing.lg)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func researchNavigationBar(palette: MarginThemePalette) -> some View {
        HStack(spacing: MarginTokens.Spacing.xs) {
            Button {
                if activeTab == 2 { browser.goBack() }
                else { restoreHistoryQuery(at: historyIndex - 1) }
            } label: {
                MarginMN4Icon(.chevronLeft, size: 14, lineWidth: 1.5)
                    .frame(width: 22)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 2, height: 26))
            .disabled(activeTab == 2 ? !browser.canGoBack : historyIndex <= 0)
            .help(activeTab == 2 ? "返回上一网页" : "上一条查询")

            Button {
                if activeTab == 2 { browser.goForward() }
                else { restoreHistoryQuery(at: historyIndex + 1) }
            } label: {
                MarginMN4Icon(.chevronRight, size: 14, lineWidth: 1.5)
                    .frame(width: 22)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 2, height: 26))
            .disabled(activeTab == 2 ? !browser.canGoForward : historyIndex + 1 >= queryHistory.count)
            .help(activeTab == 2 ? "前往下一网页" : "下一条查询")

            MN4CustomPopoverButton(
                palette: palette,
                arrowEdge: .bottom,
                minWidth: 196,
                isDisabled: queryHistory.isEmpty,
                sections: {
                    let historyItems = Array(queryHistory.enumerated().reversed()).map { index, query in
                        MN4PopoverMenuItem(id: "\(index)-\(query)", title: query, iconKind: .search) {
                            restoreHistoryQuery(at: index)
                        }
                    }
                    var sections = [MN4PopoverMenuSection(id: "history", title: "查询历史", items: historyItems)]
                    if !queryHistory.isEmpty {
                        sections.append(MN4PopoverMenuSection(id: "clear", items: [
                            MN4PopoverMenuItem(id: "clear-history", title: "清空查询历史", iconKind: .libraryTrash, isDestructive: true) {
                                queryHistory = []
                                historyIndex = -1
                                persistQueryState()
                            }
                        ]))
                    }
                    return sections
                }
            ) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13))
                    .foregroundStyle(queryHistory.isEmpty ? palette.mutedText.color : palette.secondaryText.color)
                    .frame(width: 24, height: 26)
            }
            .fixedSize()
            .help("查询历史")

            Spacer(minLength: 0)

            if isSavingPage {
                ProgressView().controlSize(.small)
                    .help("正在生成并导入网页 PDF")
            }

            Button {
                do {
                    let locked = !isQueryLocked
                    try store.setResearchPreference("research.browser.locked", value: locked ? "true" : "false")
                    isQueryLocked = locked
                    persistQueryState()
                    if !locked { syncFromFocusedCard() }
                } catch {
                    store.showToast("查询锁定设置失败：\(error.localizedDescription)")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isQueryLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 12))
                    Text(isQueryLocked ? "已锁定" : "跟随选择")
                        .font(MarginTokens.Typography.caption)
                }
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                isSelected: isQueryLocked, palette: palette,
                horizontalPadding: MarginTokens.Spacing.xs, height: 26
            ))
            .help(isQueryLocked ? "解锁后跟随选中的卡片；仍可手动搜索" : "锁定查询，切换卡片时保留当前结果")
            .accessibilityValue(isQueryLocked ? "已锁定" : "未锁定")
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: 36)
        .background(palette.toolbarBackground.color)
    }

    private var researchEngineSettings: some View {
        let palette = store.palette
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            Text("\(editingProvider.title)搜索引擎")
                .font(MarginTokens.Typography.cardTitle)
            Text("在搜索网址中用 %s 表示关键词。")
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            TextField("https://example.com/search?q=%s", text: $engineTemplateDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { saveEngineTemplate() }
            if let error = engineTemplateError {
                Text(error)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
            }
            HStack {
                Button("恢复默认") {
                    engineTemplateDraft = editingProvider.defaultTemplate
                    engineTemplateError = nil
                }
                Spacer()
                Button("取消") { isEngineSettingsPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { saveEngineTemplate() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(width: 420)
        .background(palette.cardBackground.color)
    }

    private func template(for provider: ResearchSearchProvider) -> String {
        engineTemplates[provider.rawValue] ?? provider.defaultTemplate
    }

    private func restoreBrowserPreferences() {
        var templates: [String: String] = [:]
        for provider in ResearchSearchProvider.allCases {
            if let value = store.database.getSetting(forKey: provider.preferenceKey),
               provider.searchURL(for: "query", template: value) != nil {
                templates[provider.rawValue] = value
            }
        }
        if templates != engineTemplates { engineTemplates = templates }
        let rawProvider = store.database.getSetting(forKey: "research.browser.provider") ?? "text"
        selectedProvider = ResearchSearchProvider(rawValue: rawProvider) ?? .text
        isQueryLocked = store.database.getSetting(forKey: "research.browser.locked") == "true"
    }

    private func restoreQueryState() {
        guard !didRestoreQueryState else { return }
        didRestoreQueryState = true
        if let value = store.database.getSetting(forKey: "research.browser.history"),
           let data = value.data(using: .utf8),
           let history = try? JSONDecoder().decode([String].self, from: data) {
            queryHistory = Array(history.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.suffix(64))
        }
        if queryHistory.isEmpty {
            historyIndex = -1
        } else {
            let saved = store.database.getSetting(forKey: "research.browser.history-index").flatMap(Int.init)
            historyIndex = min(max(0, saved ?? queryHistory.count - 1), queryHistory.count - 1)
        }
        if let savedQuery = store.database.getSetting(forKey: "research.browser.query") {
            queryTerm = savedQuery
        } else if queryHistory.indices.contains(historyIndex) {
            queryTerm = queryHistory[historyIndex]
        }
    }

    private func persistQueryState() {
        store.database.setSetting(queryTerm, forKey: "research.browser.query")
        store.database.setSetting(String(historyIndex), forKey: "research.browser.history-index")
        if let data = try? JSONEncoder().encode(queryHistory),
           let history = String(data: data, encoding: .utf8) {
            store.database.setSetting(history, forKey: "research.browser.history")
        }
    }

    @discardableResult
    private func consumeResearchQueryRequest() -> Bool {
        guard let request = store.researchQueryRequest,
              store.database.getSetting(forKey: "research.browser.last-request-id") != request.id.uuidString else {
            return false
        }
        let term = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return false }
        queryTerm = term
        recordQueryInHistory()
        store.database.setSetting(request.id.uuidString, forKey: "research.browser.last-request-id")
        refreshLookup(immediate: true)
        // A typed search also publishes a local query. Its correlated consumer owns that navigation.
        let pendingBrowserSearch = store.researchBrowserCommandRequest?.action == .search
            && store.researchBrowserCommandRequest?.query == term
            && store.researchBrowserCommandResult?.requestID == store.researchBrowserCommandRequest?.id
            && store.researchBrowserCommandResult?.status == .queued
        if activeTab == 2 && browser.hasPage && !pendingBrowserSearch {
            searchBrowser(recordHistory: false)
        }
        return true
    }

    private func consumeBrowserCommandRequest() {
        guard let request = store.researchBrowserCommandRequest,
              request.id != lastBrowserCommandID,
              request.owner == store.activeRoute,
              store.researchBrowserCommandResult?.requestID == request.id,
              store.researchBrowserCommandResult?.status == .queued else { return }
        lastBrowserCommandID = request.id
        cancelBrowserCommandTask()
        restoreBrowserPreferences()
        consumeResearchQueryRequest()
        activeTab = 2

        let sharedStore = store
        let complete: ResearchBrowserSession.NavigationCompletion = { [weak sharedStore] success, message in
            _ = sharedStore?.completeResearchBrowserAction(
                requestID: request.id, success: success, message: message
            )
        }
        switch request.action {
        case .search:
            queryTerm = request.query ?? ""
            refreshLookup(immediate: true)
            searchBrowser(completion: complete)
        case .back:
            browser.goBack(completion: complete)
        case .forward:
            browser.goForward(completion: complete)
        case .reload:
            browser.reload(completion: complete)
        case .stop:
            guard browser.hasPage else {
                complete(false, "尚未打开网页。")
                return
            }
            browser.stopLoading()
            complete(true, "网页载入已停止。")
        case .savePDF:
            saveBrowserCommandPDF(request)
        }
    }

    private func browserCommandIsCurrent(_ request: ResearchBrowserCommandRequest) -> Bool {
        store.activeRoute == request.owner
            && store.researchBrowserCommandRequest?.id == request.id
            && store.researchBrowserCommandResult?.requestID == request.id
            && store.researchBrowserCommandResult?.status == .queued
    }

    private func cancelBrowserCommandTask() {
        browserCommandTask?.cancel()
        if let requestID = browserCommandTaskID {
            store.completeResearchBrowserAction(
                requestID: requestID, success: false, message: "PDF 保存操作已取消。"
            )
        }
        browserCommandTask = nil
        browserCommandTaskID = nil
    }

    private func saveBrowserCommandPDF(_ request: ResearchBrowserCommandRequest) {
        guard !isSavingPage, browser.hasCompletedPage, !browser.isLoading, browser.errorMessage == nil else {
            store.completeResearchBrowserAction(
                requestID: request.id, success: false, message: "没有可保存的已载入网页，或另一次保存尚未完成。"
            )
            return
        }
        guard let path = request.outputPath, path.hasPrefix("/") else {
            store.completeResearchBrowserAction(
                requestID: request.id, success: false, message: "保存 PDF 需要明确的绝对输出路径。"
            )
            return
        }
        isSavingPage = true
        browserCommandTaskID = request.id
        browserCommandTask = Task { @MainActor in
            defer {
                isSavingPage = false
                if browserCommandTaskID == request.id {
                    browserCommandTaskID = nil
                    browserCommandTask = nil
                }
            }
            do {
                let capture = try await browser.capturePDF()
                try Task.checkCancellation()
                guard browserCommandIsCurrent(request) else { return }
                let data = capture.data
                guard data.starts(with: Data("%PDF-".utf8)) else {
                    throw NSError(domain: "AexusResearchBrowser", code: 5,
                                  userInfo: [NSLocalizedDescriptionKey: "网页没有生成有效的 PDF。"])
                }
                let target = URL(fileURLWithPath: path)
                let staging = target.deletingLastPathComponent()
                    .appendingPathComponent(".aexus-research-\(UUID().uuidString).pdf")
                defer { try? FileManager.default.removeItem(at: staging) }
                let writer = Task.detached(priority: .utility) {
                    try Task.checkCancellation()
                    try FileManager.default.createDirectory(
                        at: target.deletingLastPathComponent(), withIntermediateDirectories: true
                    )
                    try Task.checkCancellation()
                    try data.write(to: staging, options: .atomic)
                }
                try await withTaskCancellationHandler {
                    try await writer.value
                } onCancel: {
                    writer.cancel()
                }
                try Task.checkCancellation()
                guard browserCommandIsCurrent(request) else { return }
                // Only the short final rename runs on MainActor, serialized with cancellation/new commands.
                let renamed = staging.path.withCString { source in
                    target.path.withCString { destination in Darwin.rename(source, destination) }
                }
                guard renamed == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                store.completeResearchBrowserAction(
                    requestID: request.id, success: true, message: "网页 PDF 已保存。",
                    outputPath: path
                )
            } catch is CancellationError {
                store.completeResearchBrowserAction(
                    requestID: request.id, success: false, message: "PDF 保存操作已取消。"
                )
            } catch {
                store.completeResearchBrowserAction(
                    requestID: request.id, success: false, message: error.localizedDescription
                )
            }
        }
    }

    private func saveEngineTemplate() {
        let value = engineTemplateDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard editingProvider.searchURL(for: "query", template: value) != nil else {
            engineTemplateError = "请输入包含 %s 的有效 http 或 https 搜索网址。"
            return
        }
        do {
            try store.setResearchPreference(editingProvider.preferenceKey, value: value)
        } catch {
            engineTemplateError = error.localizedDescription
            return
        }
        guard store.database.getSetting(forKey: editingProvider.preferenceKey) == value else {
            engineTemplateError = "搜索引擎设置未能保存，请重试。"
            return
        }
        engineTemplates[editingProvider.rawValue] = value
        isEngineSettingsPresented = false
    }

    private func submitQuery() {
        recordQueryInHistory()
        refreshLookup(immediate: true)
        if activeTab == 2 { searchBrowser(recordHistory: false) }
    }

    private func searchBrowser(
        recordHistory: Bool = true,
        completion: ResearchBrowserSession.NavigationCompletion? = nil
    ) {
        let term = queryTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            completion?(false, "搜索词不能为空。")
            return
        }
        let target: URL?
        if let direct = URL(string: term),
           let scheme = direct.scheme?.lowercased(),
           ["http", "https"].contains(scheme), direct.host?.isEmpty == false {
            target = direct
        } else {
            target = selectedProvider.searchURL(for: term, template: template(for: selectedProvider))
        }
        guard let target else {
            store.showToast("搜索网址无效，请检查搜索引擎设置。")
            completion?(false, "搜索网址无效，请检查搜索引擎设置。")
            return
        }
        if recordHistory { recordQueryInHistory() }
        browser.load(target, completion: completion)
    }

    private func recordQueryInHistory() {
        let term = queryTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        defer { persistQueryState() }
        if queryHistory.indices.contains(historyIndex), queryHistory[historyIndex] == term { return }
        if historyIndex + 1 < queryHistory.count {
            queryHistory.removeSubrange((historyIndex + 1)..<queryHistory.count)
        }
        queryHistory.append(term)
        if queryHistory.count > 64 { queryHistory.removeFirst(queryHistory.count - 64) }
        historyIndex = queryHistory.count - 1
    }

    private func restoreHistoryQuery(at index: Int) {
        guard queryHistory.indices.contains(index) else { return }
        historyIndex = index
        queryTerm = queryHistory[index]
        persistQueryState()
        refreshLookup(immediate: true)
        if activeTab == 2 { searchBrowser(recordHistory: false) }
    }

    private func syncFromFocusedCard(force: Bool = false) {
        if force || !isQueryLocked, let candidate = focusedCardQuery, candidate != queryTerm {
            queryTerm = candidate
            recordQueryInHistory()
            if activeTab == 2 && (force || browser.hasPage) { searchBrowser(recordHistory: false) }
            return
        }
        refreshLookup(immediate: true)
    }

    private func saveWebPagePDF() {
        guard !isSavingPage, browser.hasCompletedPage, !browser.isLoading, browser.errorMessage == nil else { return }
        let targetStudySetID: String?
        if case .studySet = store.activeRoute { targetStudySetID = store.activeStudySet?.id }
        else { targetStudySetID = nil }
        isSavingPage = true

        Task { @MainActor in
            defer { isSavingPage = false }
            do {
                let capture = try await browser.capturePDF()
                let data = capture.data
                guard !data.isEmpty else {
                    throw NSError(domain: "AexusResearchBrowser", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "网页没有可保存的内容。"])
                }
                let directory = store.database.mediaDirectoryURL
                    .appendingPathComponent("research", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                var retainedByDocument = false
                defer {
                    if !retainedByDocument { try? FileManager.default.removeItem(at: directory) }
                }
                let sanitized = capture.title
                    .components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters))
                    .joined(separator: "-")
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
                var filename = ""
                for scalar in sanitized.unicodeScalars {
                    let component = String(scalar)
                    guard filename.utf8.count + component.utf8.count <= 180 else { break }
                    filename.append(contentsOf: component)
                }
                let name = filename.isEmpty ? "网页" : filename
                let url = directory.appendingPathComponent(name).appendingPathExtension("pdf")
                try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                }.value

                let folder = store.folders.first { $0.parentID == nil && $0.name == "WebDownloads" }
                    ?? store.createFolder(name: "WebDownloads")
                guard store.folders.contains(where: { $0.id == folder.id }) else {
                    throw NSError(domain: "AexusResearchBrowser", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "无法创建 WebDownloads 文件夹。"])
                }
                let documents = await store.importDocumentsInBackground(urls: [url], intoFolderID: folder.id)
                guard !documents.isEmpty else { return }
                // The native PDF importer references this path; its indexer runs after import.
                retainedByDocument = true
                if let targetStudySetID,
                   let studySet = store.database.getStudySet(id: targetStudySetID), !studySet.isTrashed {
                    for document in documents {
                        store.addDocumentToStudySet(
                            documentID: document.id, studySetID: targetStudySetID, openStudySet: false
                        )
                    }
                }
                store.showToast("网页 PDF 已保存至 WebDownloads")
            } catch {
                store.showToast("保存网页失败：\(error.localizedDescription)")
            }
        }
    }

    private func hasCrossLink(between sourceID: String, and targetID: String) -> Bool {
        store.crossLinks.contains {
            ($0.sourceNodeID == sourceID && $0.targetNodeID == targetID)
                || ($0.sourceNodeID == targetID && $0.targetNodeID == sourceID)
        }
    }

    private func linkFocusedCard(to targetID: String) {
        guard let sourceID = store.focusedNodeID,
              sourceID != targetID,
              store.nodes.contains(where: { $0.id == sourceID }),
              store.nodes.contains(where: { $0.id == targetID }),
              !hasCrossLink(between: sourceID, and: targetID) else { return }
        store.recordUndoSnapshot("建立关联线")
        store.createCrossLink(
            sourceNodeID: sourceID,
            targetNodeID: targetID,
            label: queryTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func appendDefinitionToFocusedCard() {
        guard let focusedID = store.focusedNodeID,
              var node = store.nodes.first(where: { $0.id == focusedID }) else { return }
        let definition = dictionaryDefinition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !definition.isEmpty else { return }
        let comment = "【词典释义】\(definition)"
        guard !node.comments.contains(where: { $0.content == comment }) else {
            store.showToast("这条释义已在卡片批注中")
            return
        }
        let previousNode = node
        node.comments.append(CommentBlock(kind: .plainText, content: comment))
        if store.syncNodeAndLinkedExcerpt(node, previousNode: previousNode, recordUndoActionName: "添加词典释义") {
            store.showToast("已添加到卡片批注")
        }
    }

    private func scheduleDebouncedLookup() {
        refreshLookup(immediate: false)
    }

    // Research terms are literal source text; the shared plan retains CJK/math/symbol matching.
    nonisolated private static func literalLookupPlan(for text: String) throws -> MarginSearchQueryPlan {
        return try MarginSearchQueryPlan(literalText: text)
    }

    private func refreshLookup(immediate: Bool = true) {
        lookupTask?.cancel()
        dictionaryDefinition = ""
        crossHits = []
        titleLinkMatches = []
        lookupError = nil
        titleLookupError = nil
        crossHitHighlightTerms = []
        isLookingUp = true
        let studySetID = store.activeStudySet?.id
        let trimmed = queryTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        let focusedID = store.focusedNodeID
        let activeDocID = store.activeDocument?.id
        let contentRevision = store.contentMutationRevision
        let candidateNodes = Array(
            store.nodes
                .filter { $0.parentID != nil && $0.title.count >= 2 && $0.title.count <= 28 }
                .prefix(20)
        )
        let db = store.database

        lookupTask = Task {
            if !immediate {
                do {
                    try await Task.sleep(nanoseconds: 150_000_000)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }

            let worker = Task.detached(priority: .utility) { () -> ResearchLocalLookupResult? in
                guard !Task.isCancelled else { return nil }
                var result = ResearchLocalLookupResult()
                if !trimmed.isEmpty {
                    let nsTerm = String(trimmed.prefix(64)) as NSString
                    if let copiedDefinition = DCSCopyTextDefinition(nil, nsTerm, CFRangeMake(0, nsTerm.length)) {
                        result.definition = copiedDefinition.takeRetainedValue() as String
                    }
                    guard !Task.isCancelled else { return nil }
                    do {
                        let plan = try Self.literalLookupPlan(for: trimmed)
                        result.highlightTerms = plan.positiveHighlightTerms
                        result.hits = try db.searchFTSValidated(plan: plan, limit: 24)
                            .filter { $0.entityID != focusedID }
                    } catch {
                        result.queryError = error.localizedDescription
                    }
                }
                if let documentID = activeDocID {
                    for node in candidateNodes {
                        guard !Task.isCancelled else { return nil }
                        do {
                            let plan = try Self.literalLookupPlan(for: node.title)
                            let nodeHits = try db.searchFTSValidated(
                                plan: plan,
                                documentID: documentID,
                                kinds: [.documentPage, .ocrText],
                                limit: 3
                            )
                            for hit in nodeHits {
                                if let pageIndex = hit.pageIndex,
                                   node.documentID != documentID || pageIndex != node.pageIndex {
                                    result.titleMatches.append(
                                        (node: node, pageIndex: pageIndex, snippet: hit.snippet,
                                         keyword: Self.lookupHighlightKeyword(
                                            snippet: hit.snippet, title: hit.title,
                                            terms: plan.positiveHighlightTerms
                                         ))
                                    )
                                }
                            }
                        } catch {
                            // Keep successful titles and dictionary results visible if one lookup fails.
                            if result.titleError == nil { result.titleError = error.localizedDescription }
                        }
                    }
                }
                guard !Task.isCancelled else { return nil }
                return result
            }

            let computed = await withTaskCancellationHandler(
                operation: { await worker.value },
                onCancel: { worker.cancel() }
            )
            guard !Task.isCancelled,
                  studySetID == store.activeStudySet?.id,
                  activeDocID == store.activeDocument?.id,
                  focusedID == store.focusedNodeID,
                  trimmed == queryTerm.trimmingCharacters(in: .whitespacesAndNewlines),
                  contentRevision == store.contentMutationRevision,
                  let computed else { return }
            dictionaryDefinition = computed.definition
            crossHits = computed.hits
            titleLinkMatches = computed.titleMatches
            lookupError = computed.queryError
            titleLookupError = computed.titleError
            crossHitHighlightTerms = computed.highlightTerms
            isLookingUp = false
            lookupTask = nil
        }
    }

    nonisolated private static func lookupHighlightKeyword(
        snippet rawSnippet: String, title: String, terms: [String]
    ) -> String {
        let snippet = rawSnippet.replacingOccurrences(of: "【", with: "")
            .replacingOccurrences(of: "】", with: "")
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return terms.first { snippet.range(of: $0, options: options) != nil }
            ?? terms.first { title.range(of: $0, options: options) != nil }
            ?? ""
    }

    private func highlightKeyword(for hit: SearchHit) -> String {
        Self.lookupHighlightKeyword(
            snippet: hit.snippet, title: hit.title, terms: crossHitHighlightTerms
        )
    }

    private func jumpToHit(_ hit: SearchHit) {
        let keyword = highlightKeyword(for: hit)
        if let targetStudySetID = hit.studySetID,
           store.activeStudySet?.id != targetStudySetID {
            guard let targetStudySet = store.database.getStudySet(id: targetStudySetID),
                  !targetStudySet.isTrashed else {
                store.showToast("来源学习集已移除")
                return
            }
            if let documentID = store.activeDocument?.id {
                store.recordReadingJump(fromDocID: documentID, fromPage: store.activePageIndex)
            }
            store.openStudySet(targetStudySet)
        }

        switch hit.kind {
        case .mindMapNode, .comment:
            guard let node = store.nodes.first(where: { $0.id == hit.entityID }) else {
                store.showToast("来源卡片已移除")
                return
            }
            store.jumpToMindMapNode(node.id)
            if node.documentID != nil || node.excerptID != nil {
                store.jumpToPDFSource(ofNodeID: node.id)
            }
            if hit.kind == .comment {
                store.editingNodeID = node.id
                store.isCardInspectorOpen = true
            }

        case .excerpt:
            guard let excerpt = store.database.getExcerpt(id: hit.entityID) else {
                store.showToast("来源摘录已移除")
                return
            }
            store.jumpToPDFSource(ofExcerpt: excerpt)
            if let linkedNodeID = excerpt.linkedNodeID {
                store.jumpToMindMapNode(linkedNodeID)
            }

        case .flashcard:
            guard let card = store.database.getFlashcard(id: hit.entityID) else {
                store.showToast("复习卡片已移除")
                return
            }
            mn4OpenFlashcardSearchResult(card, keyword: keyword, in: store)

        case .documentPage, .ocrText:
            guard let documentID = hit.documentID else {
                store.showToast("没有可打开的来源文档")
                return
            }
            openDocumentSource(
                documentID: documentID,
                pageIndex: hit.pageIndex ?? 0,
                keyword: keyword
            )
        }
    }

    private func openDocumentSource(
        documentID: String,
        pageIndex: Int,
        keyword: String,
        highlightRect: CodableRect? = nil
    ) {
        guard let document = store.database.getDocument(id: documentID),
              !document.isTrashed else {
            store.showToast("来源文档已移除")
            return
        }
        if let currentDocumentID = store.activeDocument?.id {
            store.recordReadingJump(fromDocID: currentDocumentID, fromPage: store.activePageIndex)
        }
        if case .studySet = store.activeRoute,
           store.activeStudySet?.documentIDs.contains(documentID) == true {
            mn4RevealDocumentPane(in: store)
            mn4SelectPrimaryDocument(id: documentID, in: store)
        } else {
            store.openDocument(document)
        }
        guard store.activeDocument?.id == documentID else {
            store.showToast("无法打开来源文档")
            return
        }
        let page = min(max(0, pageIndex), max(0, document.pageCount - 1))
        store.updateDocumentProgress(documentID: documentID, pageIndex: page)
        store.latestPulseJump = PulseJumpRequest(
            studySetID: store.activeStudySet?.id,
            documentID: documentID,
            pageIndex: page,
            highlightRect: highlightRect,
            searchKeyword: keyword.isEmpty ? nil : keyword
        )
    }
}
