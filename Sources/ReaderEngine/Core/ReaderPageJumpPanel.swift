import SwiftUI
import MarginCore

/// One jump surface is shared by the primary rail, the compact HUD and the
/// secondary reader. Page controls are distinct from the rail's view-history arrows.
@MainActor
struct ReaderPageJumpPanel: View {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: ReaderCoreController
    let document: MarginDocument
    let secondary: Bool
    let palette: MarginThemePalette
    @ObservedObject private var epubNavigation = EPUBReaderNavigationCenter.shared
    @FocusState private var inputFocused: Bool

    private var count: Int { max(1, document.pageCount) }
    private var currentPage: Int {
        min(count - 1, max(0, secondary ? (store.readerPageIndex(for: document.id) ?? document.currentPage) : store.activePageIndex))
    }
    private var input: Binding<String> {
        secondary ? $controller.secondaryPageJumpInputText : $controller.pageJumpInputText
    }
    private var target: ReaderPageNavigationModel.Input? {
        ReaderPageNavigationModel.input(input.wrappedValue, pageCount: count)
    }
    private var epubLocation: EPUBReadingLocation? {
        document.format == .epub ? epubNavigation.location(for: document.id) : nil
    }
    private var chapterItems: [TOCItem] {
        if document.format == .epub, let sections = epubNavigation.sections[document.id] {
            return sections.prefix(300).map {
                TOCItem(id: "section-\($0.sectionIndex)", title: $0.title, pageIndex: $0.sectionIndex)
            }
        }
        guard !secondary else { return [] }
        return Array(ReaderPageNavigationModel.flattenedTOC(controller.currentTOC).prefix(300))
    }
    private var unit: String { document.format == .epub ? "章" : "页" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(document.format == .epub ? "章节与阅读进度" : "跳转页码")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 8)
                Text("\(currentPage + 1) / \(count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(palette.secondaryText.color)
            }

            HStack(spacing: 8) {
                TextField("", text: input, prompt: Text("1–\(count) 或 50%"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(palette.primaryText.color)
                    .padding(.horizontal, 9)
                    .frame(height: 30)
                    .background(palette.subtleSurface.color, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(palette.cardBorder.color, lineWidth: 0.5))
                    .focused($inputFocused)
                    .onSubmit { commitInput() }
                    .accessibilityLabel("页码、章节或百分比")
                    .accessibilityIdentifier(secondary ? "reader.secondary.jump.input" : "reader.jump.input")
                Button("跳转") { commitInput() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.onAccentForeground.color)
                    .padding(.horizontal, 13)
                    .frame(height: 30)
                    .background(palette.accent.color, in: RoundedRectangle(cornerRadius: 5))
                    .disabled(target == nil)
                    .opacity(target == nil ? 0.45 : 1)
                    .accessibilityIdentifier(secondary ? "reader.secondary.jump.commit" : "reader.jump.commit")
            }
            Text(document.format == .epub ? "输入章节编号，或用百分比定位全文。" : "输入实际页码，或用百分比定位文档。")
                .font(.system(size: 10.5))
                .foregroundStyle(palette.mutedText.color)

            if let location = epubLocation {
                VStack(alignment: .leading, spacing: 4) {
                    Text(location.sectionTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(2)
                    Text("本章 \(location.viewportPageIndex + 1) / \(location.viewportPageCount) 页 · 全文 \(Int((location.bookProgress * 100).rounded()))%")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(palette.secondaryText.color)
                }
            }

            HStack {
                Button { turnPage(-1) } label: {
                    HStack(spacing: 5) {
                        MarginMN4Icon(.chevronLeft, size: 10)
                        Text("上一页")
                    }
                }
                .disabled(!canTurn(-1))
                .accessibilityIdentifier("reader.jump.previousPage")
                Spacer()
                Button { turnPage(1) } label: {
                    HStack(spacing: 5) {
                        Text("下一页")
                        MarginMN4Icon(.chevronRight, size: 10)
                    }
                }
                .disabled(!canTurn(1))
                .accessibilityIdentifier("reader.jump.nextPage")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(palette.accent.color)
            .buttonStyle(.plain)

            ReaderPageJumpThumbnailStrip(document: document, currentPage: currentPage,
                                         theme: store.theme, preserveImageColors: store.darkModePreserveImageColors,
                                         palette: palette) { jump(to: $0, close: true) }

            if !document.bookmarks.isEmpty {
                Divider().overlay(palette.divider.color)
                HStack(spacing: 7) {
                    MarginMN4Icon(.bookmark, size: 13).foregroundStyle(palette.secondaryText.color)
                    ForEach(Array(document.bookmarks.sorted().filter { $0 >= 0 && $0 < count }.prefix(7)), id: \.self) { page in
                        Button("\(page + 1)") { jump(to: page, close: true) }
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(palette.accent.color)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(palette.subtleSurface.color, in: RoundedRectangle(cornerRadius: 4))
                            .buttonStyle(.plain)
                    }
                }
            }

            if !chapterItems.isEmpty {
                Divider().overlay(palette.divider.color)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(chapterItems) { item in
                            Button { jump(to: item.pageIndex, close: true) } label: {
                                HStack(spacing: 8) {
                                    Text(item.title)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    Text("\(item.pageIndex + 1)")
                                        .monospacedDigit()
                                        .foregroundStyle(palette.mutedText.color)
                                }
                                .font(.system(size: 11.5))
                                .foregroundStyle(item.pageIndex == currentPage ? palette.accent.color : palette.primaryText.color)
                                .padding(.leading, CGFloat(min(6, max(0, item.level))) * 9)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 138)
                .accessibilityIdentifier("reader.jump.chapters")
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(palette.cardElevatedBackground.color)
        .mn4ReaderArrowCursor()
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onAppear { inputFocused = true }
        .onExitCommand { dismiss() }
        .accessibilityIdentifier(secondary ? "reader.secondary.pageJump" : "reader.pageJump")
    }

    private func dismiss() {
        if secondary { controller.isSecondaryPageJumpPopoverPresented = false }
        else { controller.isPageJumpPopoverPresented = false }
    }

    private func commitInput() {
        guard let target else { return }
        switch target {
        case .page(let page): jump(to: page, close: true)
        case .progress(let fraction):
            if document.format == .epub, epubNavigation.location(for: document.id) != nil {
                if !secondary { store.recordReadingJump(fromDocID: document.id, fromPage: currentPage) }
                epubNavigation.seek(documentID: document.id, bookProgress: fraction)
                dismiss()
            } else {
                jump(to: ReaderPageNavigationModel.pageIndex(fraction: fraction, pageCount: count), close: true)
            }
        }
    }

    private func jump(to page: Int, close: Bool) {
        guard page >= 0, page < count else { return }
        if secondary {
            controller.jumpSecondaryDocumentToPage(page, documentID: document.id, in: store)
        } else {
            guard store.activeDocument?.id == document.id else { return }
            controller.jumpToPage(page, in: store)
        }
        input.wrappedValue = "\(page + 1)"
        if close { dismiss() }
    }

    private func canTurn(_ direction: Int) -> Bool {
        if let location = epubLocation {
            return direction < 0
                ? location.sectionIndex > 0 || location.viewportPageIndex > 0
                : location.sectionIndex < location.sectionCount - 1 || location.viewportPageIndex < location.viewportPageCount - 1
        }
        return direction < 0 ? currentPage > 0 : currentPage < count - 1
    }

    private func turnPage(_ direction: Int) {
        if epubLocation != nil { epubNavigation.step(documentID: document.id, direction: direction) }
        else { jump(to: min(count - 1, max(0, currentPage + direction)), close: false) }
    }
}

@MainActor
private struct ReaderPageJumpThumbnailStrip: View {
    let document: MarginDocument
    let currentPage: Int
    let theme: ThemePreset
    let preserveImageColors: Bool
    let palette: MarginThemePalette
    let onJump: (Int) -> Void
    @ObservedObject private var thumbnails = ReaderPageThumbnailCache.shared

    private var pages: [Int] {
        let count = max(1, document.pageCount)
        let start = min(max(0, currentPage - 2), max(0, count - 5))
        return Array(start..<min(count, start + 5))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(pages, id: \.self) { page in
                Button { onJump(page) } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            palette.bookPageBg.color
                            if let image = thumbnails.thumbnail(for: document.filePath, pageIndex: page,
                                                                theme: theme, preserveImageColors: preserveImageColors) {
                                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                            } else {
                                MarginMN4Icon(document.format == .epub ? .studySegmentReader : .singleDocument, size: 18)
                                    .foregroundStyle(palette.mutedText.color)
                            }
                        }
                        .frame(height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .stroke(page == currentPage ? palette.accent.color : palette.divider.color,
                                    lineWidth: page == currentPage ? 1.5 : 0.5))
                        Text("\(page + 1)")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(page == currentPage ? palette.accent.color : palette.secondaryText.color)
                    }
                    .frame(width: 49)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("跳转到第 \(page + 1) \(document.format == .epub ? "章" : "页")")
                .accessibilityIdentifier("reader.jump.thumbnail.\(page)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
