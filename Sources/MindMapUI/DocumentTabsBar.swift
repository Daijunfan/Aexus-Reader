import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MindMapCore

/// SwiftUI may retain old rows after removal. Those rows keep only presentation
/// values, never the closed document or its store.
private struct DocumentTabSnapshot: Identifiable, Equatable {
    let id: UUID
    let title: String
    let isDirty: Bool
    let path: String?
}

/// Custom top-and-sides border stroke so an active attached tab merges
/// seamlessly into the toolbar surface directly below it.
private struct AttachedTabBorder: Shape {
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width / 2, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY),
                          control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r),
                          control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

/// Document navigation integrated directly into the native 38pt macOS titlebar.
/// WorkspaceDocuments forwards store changes to refresh these value snapshots.
@MainActor
public struct DocumentTabsBar: View {
    @ObservedObject private var documents: WorkspaceDocuments
    private let onDuplicate: ((UUID) -> Void)?
    private let onReorder: ((UUID, Int) -> Void)?
    @State private var hoveredTabID: UUID?
    @State private var draggedTabID: UUID?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh

    public init(documents: WorkspaceDocuments,
                onDuplicate: ((UUID) -> Void)? = nil,
                onReorder: ((UUID, Int) -> Void)? = nil) {
        self.documents = documents
        self.onDuplicate = onDuplicate
        self.onReorder = onReorder
    }

    private var tabs: [DocumentTabSnapshot] {
        documents.documents.map {
            DocumentTabSnapshot(id: $0.id, title: $0.title,
                                isDirty: $0.store.isDirty, path: $0.store.fileURL?.path)
        }
    }

    private var quietMotion: Bool { reduceMotion || snapshotRecorder != nil }

    private var effectiveLeadingInset: CGFloat {
        documents.titlebarLeadingInset > 0
            ? documents.titlebarLeadingInset
            : WorkspaceWindowConfiguration.defaultTrafficLightLeadingInset
    }

    private var tabTransition: AnyTransition {
        quietMotion ? .identity : .asymmetric(
            insertion: .opacity.combined(with: .offset(x: MindMapTheme.Spacing.sm)),
            removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .leading))
        )
    }

    private func computeTabWidth(availableWidth: CGFloat, count: Int) -> CGFloat {
        let minW = WorkspaceWindowConfiguration.tabMinWidth
        let maxW = WorkspaceWindowConfiguration.tabMaxWidth
        let idealW = WorkspaceWindowConfiguration.tabIdealWidth
        guard count > 0, availableWidth.isFinite, availableWidth > 0 else { return idealW }
        let usable = max(0, availableWidth - 36)
        let candidate = floor(usable / CGFloat(count))
        return min(maxW, max(minW, candidate))
    }

    public var body: some View {
        let displayedTabs = tabs
        let hairline = MindMapTheme.hairline(for: displayScale)
        ZStack(alignment: .bottom) {
            MindMapTheme.chrome
                .overlay {
                    TitlebarDragRegion(onDoubleClick: createBlankMap)
                }

            Rectangle()
                .fill(MindMapTheme.separator)
                .frame(height: hairline)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            HStack(alignment: .bottom, spacing: 0) {
                homeButton
                    .padding(.bottom, 5)

                Rectangle()
                    .fill(MindMapTheme.separator)
                    .frame(width: hairline, height: 16)
                    .padding(.horizontal, MindMapTheme.Spacing.sm)
                    .padding(.bottom, 11)
                    .accessibilityHidden(true)

                GeometryReader { geometry in
                    let tabWidth = computeTabWidth(availableWidth: geometry.size.width,
                                                   count: displayedTabs.count)
                    HStack(alignment: .bottom, spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .bottom, spacing: 0) {
                                    ForEach(Array(displayedTabs.enumerated()), id: \.element.id) { index, tab in
                                        let isSelected = documents.activeID == tab.id
                                        let nextTab = index + 1 < displayedTabs.count ? displayedTabs[index + 1] : nil
                                        let nextSelected = nextTab.map { documents.activeID == $0.id } ?? false
                                        let nextHovered = nextTab.map { hoveredTabID == $0.id } ?? false
                                        let showTrailingDivider = nextTab != nil
                                            && !isSelected && !nextSelected
                                            && hoveredTabID != tab.id && !nextHovered

                                        HStack(spacing: 0) {
                                            tabView(tab: tab,
                                                    index: index,
                                                    total: displayedTabs.count,
                                                    width: tabWidth,
                                                    selected: isSelected)
                                            if showTrailingDivider {
                                                Rectangle()
                                                    .fill(MindMapTheme.separator)
                                                    .frame(width: hairline, height: 14)
                                                    .padding(.bottom, 8)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                        .id(tab.id)
                                        .transition(tabTransition)
                                    }
                                }
                                .animation(quietMotion ? nil : MindMapMotion.reflow,
                                           value: displayedTabs.map(\.id))
                            }
                            .frame(maxWidth: min(geometry.size.width,
                                                 CGFloat(displayedTabs.count) * tabWidth + CGFloat(max(0, displayedTabs.count - 1)) * hairline),
                                   alignment: .leading)
                            .onAppear {
                                if let id = documents.activeID { proxy.scrollTo(id, anchor: .center) }
                            }
                            .onChange(of: documents.activeID) { _, id in
                                guard let id else { return }
                                withAnimation(quietMotion ? nil : MindMapMotion.panel) {
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                        }

                        newTabButton
                            .padding(.leading, MindMapTheme.Spacing.xxs)
                            .padding(.bottom, 6)

                        TitlebarDragRegion(onDoubleClick: createBlankMap)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
            .padding(.leading, effectiveLeadingInset)
            .padding(.trailing, MindMapTheme.Spacing.sm)
            .frame(height: WorkspaceWindowConfiguration.titlebarHeight)
        }
        .frame(height: WorkspaceWindowConfiguration.titlebarHeight)
        .foregroundStyle(MindMapTheme.primaryText)
        .transaction { transaction in
            if quietMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(zh ? "已打开的文档" : "Open Documents")
        .snapshotGeometry("documents.tabs")
    }

    private var homeButton: some View {
        Button {
            do { try documents.showHome() }
            catch { documents.presentError(error) }
        } label: {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.home, size: 15)
                    .foregroundStyle(documents.isHome ? MindMapTheme.primaryText : MindMapTheme.secondaryText)
                Text(zh ? "首页" : "Home")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(documents.isHome ? MindMapTheme.primaryText : MindMapTheme.secondaryText)
            }
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(height: 28)
        }
        .buttonStyle(NativeActionButtonStyle(identifier: "documents.home", title: zh ? "首页" : "Home", kind: .tab, selected: documents.isHome))
        .help(zh ? "首页 — 最近文件与模板 (⇧⌘H)" : "Home — Recent files and templates (⇧⌘H)")
        .accessibilityIdentifier("documents.home")
        .accessibilityLabel(zh ? "首页" : "Home")
        .accessibilityHint(zh ? "返回最近文件与模板，同时保持当前文档打开" : "Return to Recent files and templates while keeping your documents open")
        .accessibilityAddTraits(documents.isHome ? .isSelected : [])
        .snapshotGeometry("documents.home")
    }

    private var newTabButton: some View {
        Button {
            _ = documents.perform("new")
        } label: {
            MindMapIcon(.plus, size: 14)
                .foregroundStyle(MindMapTheme.secondaryText)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(NativeActionButtonStyle(identifier: "documents.new", title: zh ? "新建文档" : "New Document", kind: .tab))
        .help(zh ? "新建文档 — 选择模板 (⌘N)" : "New Document — Choose a template (⌘N)")
        .accessibilityIdentifier("documents.new")
        .accessibilityLabel(zh ? "新建文档" : "New Document")
        .accessibilityHint(zh ? "打开模板库，同时保持当前文档打开" : "Open the template gallery while keeping your documents open")
        .snapshotGeometry("documents.new")
    }

    @ViewBuilder
    private func tabView(tab: DocumentTabSnapshot, index: Int, total: Int,
                         width: CGFloat, selected: Bool) -> some View {
        let item = DocumentTabItem(
            tab: tab,
            width: width,
            selected: selected,
            canCloseOthers: total > 1,
            canCloseRight: index < total - 1,
            onHoverChange: { isHovered in
                if isHovered { hoveredTabID = tab.id }
                else if hoveredTabID == tab.id { hoveredTabID = nil }
            },
            activate: activateAction(for: tab.id),
            close: closeAction(for: tab.id),
            newMap: createBlankMap,
            duplicate: duplicateAction(for: tab.id),
            revealInFinder: tab.path.map { path in { revealFile(path) } },
            closeOthers: { closeOtherTabs(keeping: tab.id) },
            closeRight: { closeTabsToRight(of: tab.id) }
        )
        if let onReorder {
            item
                .onDrag {
                    draggedTabID = tab.id
                    return NSItemProvider(object: tab.id.uuidString as NSString)
                }
                .onDrop(of: [UTType.plainText],
                        delegate: DocumentTabDropDelegate(
                            targetID: tab.id,
                            targetIndex: index,
                            draggedTabID: $draggedTabID,
                            onReorder: onReorder
                        ))
        } else {
            item
        }
    }

    private func createBlankMap() {
        do { _ = try documents.newDocument() }
        catch { documents.presentError(error) }
    }

    private func activateAction(for id: UUID) -> () -> Void {
        { [weak documents = documents] in
            guard let documents,
                  documents.documents.contains(where: { $0.id == id }) else { return }
            do { try documents.activate(id) }
            catch { documents.presentError(error) }
        }
    }

    private func closeAction(for id: UUID) -> () -> Void {
        { [weak documents = documents] in
            guard let documents,
                  documents.documents.contains(where: { $0.id == id }) else { return }
            do { _ = try documents.close(id) }
            catch { documents.presentError(error) }
        }
    }

    private func duplicateAction(for id: UUID) -> () -> Void {
        { [weak documents = documents, onDuplicate] in
            if let onDuplicate {
                onDuplicate(id)
                return
            }
            guard let documents,
                  let source = documents.documents.first(where: { $0.id == id }) else { return }
            do { _ = try documents.newDocument(source.store.workbook) }
            catch { documents.presentError(error) }
        }
    }

    private func revealFile(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func closeOtherTabs(keeping id: UUID) {
        let targets = documents.documents.map(\.id).filter { $0 != id }
        for target in targets {
            guard documents.documents.contains(where: { $0.id == target }) else { continue }
            do {
                let closed = try documents.close(target)
                if !closed { break }
            } catch {
                documents.presentError(error)
                break
            }
        }
    }

    private func closeTabsToRight(of id: UUID) {
        let ids = documents.documents.map(\.id)
        guard let anchor = ids.firstIndex(of: id), anchor + 1 < ids.count else { return }
        for target in ids[(anchor + 1)...] {
            guard documents.documents.contains(where: { $0.id == target }) else { continue }
            do {
                let closed = try documents.close(target)
                if !closed { break }
            } catch {
                documents.presentError(error)
                break
            }
        }
    }
}

@MainActor
private struct DocumentTabDropDelegate: DropDelegate {
    let targetID: UUID
    let targetIndex: Int
    @Binding var draggedTabID: UUID?
    let onReorder: (UUID, Int) -> Void

    func dropEntered(info: DropInfo) {
        guard let sourceID = draggedTabID, sourceID != targetID else { return }
        onReorder(sourceID, targetIndex)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedTabID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

@MainActor
private struct DocumentTabItem: View {
    let tab: DocumentTabSnapshot
    let width: CGFloat
    let selected: Bool
    let canCloseOthers: Bool
    let canCloseRight: Bool
    let onHoverChange: (Bool) -> Void
    let activate: () -> Void
    let close: () -> Void
    let newMap: () -> Void
    let duplicate: () -> Void
    let revealInFinder: (() -> Void)?
    let closeOthers: () -> Void
    let closeRight: () -> Void

    @State private var hovered = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh

    private var showsCloseSlot: Bool { selected || hovered || tab.isDirty }
    private var showsCloseGlyph: Bool { hovered || (selected && !tab.isDirty) }
    private var showsDirtyDot: Bool { tab.isDirty && !hovered }
    private var quietMotion: Bool { reduceMotion || snapshotRecorder != nil }

    private var attachedShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: WorkspaceWindowConfiguration.tabTopCornerRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: WorkspaceWindowConfiguration.tabTopCornerRadius,
            style: .continuous
        )
    }

    private var inactiveHoverShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
    }

    var body: some View {
        let hairline = MindMapTheme.hairline(for: displayScale)
        HStack(spacing: 0) {
            Button(action: activate) {
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    MindMapIcon(.document, size: 14)
                        .foregroundStyle(selected ? MindMapTheme.primaryText : MindMapTheme.secondaryText)
                    Text(tab.title)
                        .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                        .foregroundStyle(selected ? MindMapTheme.primaryText : MindMapTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: MindMapTheme.Spacing.xxs)
                }
                .padding(.leading, 10)
                .padding(.trailing, 2)
                .frame(maxWidth: .infinity)
                .frame(height: 31)
                .contentShape(Rectangle())
            }
            .buttonStyle(NativeActionButtonStyle(identifier: "documents.activate." + tab.id.uuidString, title: tab.title, kind: .plain))
            .accessibilityIdentifier("documents.activate." + tab.id.uuidString)
            .accessibilityLabel(tab.title)
            .accessibilityHint(zh ? "切换到此已打开的文档" : "Resume this open document")
            .snapshotGeometry("documents.activate." + tab.id.uuidString)
            .accessibilityValue(tab.isDirty ? (zh ? "未保存更改" : "Unsaved changes") : (zh ? "已保存" : "Saved"))
            .accessibilityAddTraits(selected ? .isSelected : [])

            // Sibling close button: dirty 6pt dot morphs smoothly into × on hover.
            Button(action: close) {
                ZStack {
                    Circle()
                        .fill(selected ? MindMapTheme.brandAccent.opacity(0.85) : MindMapTheme.secondaryText.opacity(0.85))
                        .frame(width: 6, height: 6)
                        .scaleEffect(showsDirtyDot ? 1 : 0.4)
                        .opacity(showsDirtyDot ? 1 : 0)
                    MindMapIcon(.close, size: 11)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .scaleEffect(showsCloseGlyph ? 1 : 0.6)
                        .opacity(showsCloseGlyph ? 1 : 0)
                }
                .frame(width: 20, height: 20)
                .animation(quietMotion ? nil : MindMapMotion.hover, value: showsDirtyDot)
                .animation(quietMotion ? nil : MindMapMotion.hover, value: showsCloseGlyph)
            }
            .buttonStyle(NativeActionButtonStyle(identifier: "documents.close." + tab.id.uuidString, title: (zh ? "关闭 " : "Close ") + tab.title, kind: .tab))
            .opacity(showsCloseSlot ? 1 : 0)
            .disabled(!(selected || hovered))
            .allowsHitTesting(selected || hovered)
            .accessibilityHidden(!(selected || hovered))
            .accessibilityIdentifier("documents.close." + tab.id.uuidString)
            .accessibilityLabel((zh ? "关闭 " : "Close ") + tab.title)
            .help((zh ? "关闭 " : "Close ") + tab.title)
            .padding(.trailing, 6)
            .snapshotGeometry("documents.close." + tab.id.uuidString)
        }
        .frame(width: width, height: 31)
        .background {
            if selected {
                attachedShape
                    .fill(MindMapTheme.activeTab)
                    // Extend 1px down to cleanly cover the titlebar bottom hairline.
                    .padding(.bottom, -hairline)
            } else if hovered {
                inactiveHoverShape
                    .fill(MindMapTheme.hoverFill)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 3)
            }
        }
        .overlay {
            if selected {
                AttachedTabBorder(cornerRadius: WorkspaceWindowConfiguration.tabTopCornerRadius)
                    .stroke(MindMapTheme.activeTabBorder, lineWidth: hairline)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered in
            hovered = isHovered
            onHoverChange(isHovered)
        }
        .onDisappear {
            if hovered {
                hovered = false
                onHoverChange(false)
            }
        }
        .animation(quietMotion ? nil : MindMapMotion.hover, value: hovered)
        .animation(quietMotion ? nil : MindMapMotion.panel, value: selected)
        .help(tab.path ?? tab.title)
        .contextMenu {
            Button(zh ? "新建脑图" : "New Map", action: newMap)
            Button(zh ? "创建副本" : "Duplicate", action: duplicate)
            if let revealInFinder {
                Button(zh ? "在访达中显示" : "Reveal in Finder", action: revealInFinder)
            }
            Divider()
            Button(zh ? "关闭标签页" : "Close Tab", action: close)
            Button(zh ? "关闭其他标签页" : "Close Other Tabs", action: closeOthers)
                .disabled(!canCloseOthers)
            Button(zh ? "关闭右侧标签页" : "Close Tabs to the Right", action: closeRight)
                .disabled(!canCloseRight)
        }
        .accessibilityElement(children: .contain)
        .snapshotGeometry("documents.tab." + tab.id.uuidString)
    }
}
