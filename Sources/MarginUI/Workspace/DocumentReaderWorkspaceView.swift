import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import MarginCore
import ReaderEngine

/// A document route owns its reader and tabs independently of any learning set.
@MainActor
public struct DocumentReaderWorkspaceView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @Environment(\.mn4WindowIsFullScreen) private var isWindowFullScreen

    @State private var isThemePopoverPresented = false
    @State private var isImmersiveBottomDockVisible = true
    @State private var isDocumentPickerPresented = false
    @State private var isFileImporterPresented = false
    @State private var documentSearchText = ""
    @State private var attachDocument: MarginDocument?
    @State private var importTask: Task<Void, Never>?
    @State private var isImporting = false
    @State private var navigationRevision: UInt64 = 0
    @State private var targetedDocumentTabID: String?
    @State private var hoveredTabID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredCloseTabID: String?
    @State private var undoKeyMonitor: Any?
    @StateObject private var keyboardWindowReference = WorkspaceKeyboardWindowReference()
    private static let tabDragPrefix = "aexus-margin.reader-tab:"
    private let documentPickerContentOnly: Bool

    public init(store: MarginWorkspaceStore) {
        self.store = store
        self.documentPickerContentOnly = false
    }

    private init(store: MarginWorkspaceStore, documentPickerContentOnly: Bool) {
        self.store = store
        self.documentPickerContentOnly = documentPickerContentOnly
    }

    /// Hosts the live picker content without opening a native presentation window.
    static func documentPickerSnapshot(store: MarginWorkspaceStore) -> Self {
        Self(store: store, documentPickerContentOnly: true)
    }

    private var readerDocuments: [MarginDocument] {
        store.openReaderDocuments.filter { !$0.isTrashed }
    }

    private var availableDocuments: [MarginDocument] {
        let query = documentSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.documents.filter { document in
            !document.isTrashed
                && (query.isEmpty || document.title.localizedCaseInsensitiveContains(query))
        }
    }

    private static let importContentTypes: [UTType] = {
        var types: [UTType] = [.pdf, .epub, .plainText, .image]
        for fileExtension in DocumentFormat.supportedFileExtensions.sorted() {
            if let type = UTType(filenameExtension: fileExtension), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()

    @ViewBuilder
    public var body: some View {
        if documentPickerContentOnly {
            documentPicker
        } else {
            liveWorkspaceContent
        }
    }

    private var liveWorkspaceContent: some View {
        VStack(spacing: 0) {
            if !store.isReaderImmersive {
                DocumentReaderTopToolbarView(
                    store: store,
                    isThemePopoverPresented: $isThemePopoverPresented,
                    onAttachToStudySet: {
                        isDocumentPickerPresented = false
                        isThemePopoverPresented = false
                        attachDocument = store.activeDocument
                    }
                )
                .layoutPriority(2)
            } else if !isWindowFullScreen {
                // Keep the native 32pt titlebar rail clear of the document NSScrollView so
                // macOS AppKit does not attach a BackdropView scroll-pocket that blanks
                // cacheDisplay captures or clips text under the traffic-light buttons.
                Color.clear
                    .frame(height: DocumentReaderTopToolbarView.titlebarRailHeight)
            }
            HStack(spacing: 0) {
                if store.isDocumentLibrarySidebarOpen && !store.isReaderImmersive {
                    DocumentReaderLibrarySidebarView(
                        store: store,
                        isImporting: isImporting,
                        onImport: {
                            isDocumentPickerPresented = false
                            isThemePopoverPresented = false
                            isFileImporterPresented = true
                        },
                        onClose: {
                            withAnimation(MarginTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: reduceMotion)) {
                                store.isDocumentLibrarySidebarOpen = false
                            }
                        }
                    )
                    .frame(width: 276)
                    .background {
                        DocumentReaderWorkspaceBoundsMarker(
                            identifier: "document.librarySidebar",
                            label: "文档库侧栏"
                        )
                        .allowsHitTesting(false)
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    WorkspaceHairline(.vertical, palette: store.palette)
                }
                VStack(spacing: 0) {
                    if !store.isReaderImmersive || store.isPDFPageOrganizerExpanded {
                        if store.readerShowsDocumentTabs || store.isPDFPageOrganizerExpanded {
                            documentTabStrip
                        }
                        if store.activeDocument?.format != .media && !store.isPDFPageOrganizerExpanded {
                            DocumentReaderTopToolbarView(
                                store: store,
                                isThemePopoverPresented: $isThemePopoverPresented,
                                isDocumentControls: true,
                                onAttachToStudySet: {
                                    isDocumentPickerPresented = false
                                    isThemePopoverPresented = false
                                    attachDocument = store.activeDocument
                                }
                            )
                        }
                    }
                    if store.isPDFPageOrganizerExpanded, store.activeDocument?.format == .pdf {
                        ReaderSideDrawerView(store: store, expandedOrganizer: true)
                    } else {
                        HStack(spacing: 0) {
                            ReaderAnnotationWorkbenchView(store: store, includeSideDrawer: false)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(
                                    .top,
                                    store.isReaderImmersive
                                        ? V16ChromeImmersiveControls.topSafeContentInset(isWindowFullScreen: isWindowFullScreen)
                                        : 0
                                )
                                .padding(
                                    .bottom,
                                    (store.isReaderImmersive && isImmersiveBottomDockVisible)
                                        ? V16ChromeImmersiveControls.bottomDockSafeContentInset
                                        : 0
                                )
                                .animation(
                                    MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion),
                                    value: store.isReaderImmersive && isImmersiveBottomDockVisible
                                )
                            if store.activeDocument?.format != .media && store.isLeftDrawerOpen && !store.isReaderImmersive {
                                WorkspaceHairline(.vertical, palette: store.palette)
                                ReaderSideDrawerView(store: store)
                                    .accessibilityIdentifier("document.pageFinder")
                                    .background {
                                        DocumentReaderWorkspaceBoundsMarker(
                                            identifier: "document.pageFinder",
                                            label: "书页查找"
                                        )
                                        .allowsHitTesting(false)
                                    }
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                            if store.isResearchDrawerOpen && !store.isReaderImmersive {
                                WorkspaceHairline(.vertical, palette: store.palette)
                                ResearchReferenceDrawerView(store: store)
                                    .frame(width: 316)
                                    .background {
                                        DocumentReaderWorkspaceBoundsMarker(
                                            identifier: "document.research",
                                            label: "研究浏览器"
                                        )
                                        .allowsHitTesting(false)
                                    }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(store.palette.readerBackdrop.color)
        .background {
            DocumentReaderWorkspaceBoundsMarker()
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if store.isReaderImmersive {
                V16ChromeImmersiveControls(
                    store: store,
                    placement: .top,
                    isThemePopoverPresented: $isThemePopoverPresented,
                    onAttachToStudySet: { attachDocument = store.activeDocument }
                )
            }
        }
        .overlay(alignment: .bottom) {
            if store.isReaderImmersive {
                V16ChromeImmersiveControls(
                    store: store,
                    placement: .bottom,
                    isThemePopoverPresented: $isThemePopoverPresented,
                    isBottomDockVisible: $isImmersiveBottomDockVisible,
                    onAttachToStudySet: { attachDocument = store.activeDocument }
                )
            }
        }
        .environment(\.workspacePalette, store.palette)
        .preferredColorScheme(store.palette.isDark ? .dark : .light)
        .tint(store.palette.accent.color)
        .background {
            WorkspaceKeyboardWindowAnchor(reference: keyboardWindowReference)
                .frame(width: 0, height: 0)
        }
        .accessibilityIdentifier("document.workspace")
        .sheet(item: $attachDocument) { document in
            DocumentReaderAttachStudySetSheet(store: store, document: document)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: Self.importContentTypes,
            allowsMultipleSelection: true,
            onCompletion: handleFileImport
        )
        .onChange(of: store.activeDocument?.id) { _, _ in
            navigationRevision &+= 1
            isDocumentPickerPresented = false
            isThemePopoverPresented = false
            attachDocument = nil
        }
        .onChange(of: store.isReaderImmersive) { _, isImmersive in
            guard isImmersive else { return }
            isImmersiveBottomDockVisible = true
            isDocumentPickerPresented = false
            isThemePopoverPresented = false
            attachDocument = nil
        }
        .onExitCommand {
            if store.isReaderImmersive {
                store.isReaderImmersive = false
            }
        }
        .onReceive(store.$uiPresentationRequest) { request in
            guard let request else { return }
            Task { @MainActor in
                guard store.uiPresentationRequest?.id == request.id,
                      handlePresentationRequest(request) else { return }
                if store.uiPresentationRequest?.id == request.id {
                    store.uiPresentationRequest = nil
                }
            }
        }
        .onAppear(perform: installUndoKeyMonitor)
        .onDisappear {
            if let undoKeyMonitor { NSEvent.removeMonitor(undoKeyMonitor) }
            undoKeyMonitor = nil
            importTask?.cancel()
            importTask = nil
            isImporting = false
            isFileImporterPresented = false
            isDocumentPickerPresented = false
            isThemePopoverPresented = false
            attachDocument = nil
        }
        .dropDestination(for: URL.self) { urls, _ in
            let documents = urls.filter { $0.isFileURL && DocumentFormat.isSupported($0) }
            guard !documents.isEmpty, !isImporting else { return false }
            importDocuments(documents)
            return true
        }
    }

    private func installUndoKeyMonitor() {
        guard undoKeyMonitor == nil else { return }
        undoKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard store.isDocumentReaderVisible, let window = keyboardWindowReference.window,
                  event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                  NSApp.modalWindow == nil, event.charactersIgnoringModifiers?.lowercased() == "z",
                  (window.firstResponder as? NSTextView)?.isEditable != true else { return event }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let session = ReaderAnnotationSessionController.shared
            if flags == [.command], session.canUnifiedUndo(in: store) {
                session.unifiedUndo(in: store)
                return nil
            }
            if flags == [.command, .shift], session.canUnifiedRedo(in: store) {
                session.unifiedRedo(in: store)
                return nil
            }
            return event
        }
    }

    private var documentTabStrip: some View {
        let palette = store.palette
        return HStack(spacing: 0) {
            GeometryReader { geometry in
                let count = max(1, readerDocuments.count)
                let idealWidth = geometry.size.width / CGFloat(count)
                let fittedWidth = min(340, max(136, floor(idealWidth)))
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            ForEach(readerDocuments) { document in
                                documentTab(document, tabWidth: fittedWidth)
                                    .id(document.id)
                            }
                        }
                    }
                    .onAppear {
                        if let documentID = store.activeDocument?.id {
                            proxy.scrollTo(documentID, anchor: .center)
                        }
                    }
                    .onChange(of: store.activeDocument?.id) { _, documentID in
                        if let documentID {
                            proxy.scrollTo(documentID, anchor: .center)
                        }
                    }
                }
            }
            openedDocumentsMenu
                .dropDestination(for: String.self) { values, _ in
                    guard let payload = values.first, payload.hasPrefix(Self.tabDragPrefix),
                          let lastID = readerDocuments.last?.id else { return false }
                    let sourceID = String(payload.dropFirst(Self.tabDragPrefix.count))
                    guard sourceID != lastID,
                          readerDocuments.contains(where: { $0.id == sourceID }) else { return false }
                    store.moveReaderDocument(sourceID, after: lastID)
                    targetedDocumentTabID = nil
                    return true
                }
            if isImporting {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 30, height: MarginTokens.docTabBarHeight)
                    .help("正在导入文档")
                    .accessibilityLabel("正在导入文档")
            }
            Rectangle()
                .fill(palette.divider.color)
                .frame(width: MarginTokens.Stroke.hairline, height: 18)
                .accessibilityHidden(true)
            Button {
                isThemePopoverPresented = false
                documentSearchText = ""
                isDocumentPickerPresented.toggle()
            } label: {
                MarginMN4Icon(.plus, size: 15)
                    .frame(width: 32, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.secondaryText.color)
            .workspacePointingHand()
            .help("打开文档")
            .accessibilityLabel("打开文档")
            .accessibilityIdentifier("document.tabs.add")
            .onDrop(of: [VirtualPDFSelection.dragType], isTargeted: nil) { providers in
                store.acceptVirtualPDFDrop(providers, mode: .create) {
                    isDocumentPickerPresented = false
                }
            }
            .popover(isPresented: $isDocumentPickerPresented, arrowEdge: .bottom) {
                documentPicker
            }
            .padding(.horizontal, 4)
        }
        .frame(height: MarginTokens.docTabBarHeight)
        .background(palette.docTabStripBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .allowsHitTesting(false)
        }
        .workspaceArrowCursor()
        .accessibilityIdentifier("document.tabs")
    }

    private var openedDocumentsMenu: some View {
        MN4CustomPopoverButton(
            palette: store.palette,
            arrowEdge: .bottom,
            minWidth: 210,
            sections: {
                var sections = [MN4PopoverMenuSection(id: "openDocs", title: "已打开文档", items: readerDocuments.map { document in
                    MN4PopoverMenuItem(
                        id: "open.\(document.id)",
                        title: document.title,
                        iconKind: .singleDocument,
                        isSelected: store.activeDocument?.id == document.id
                    ) {
                        store.selectReaderDocument(document.id)
                    }
                })]
                var closeItems: [MN4PopoverMenuItem] = []
                if let activeID = store.activeDocument?.id {
                    closeItems.append(MN4PopoverMenuItem(id: "close.other", title: "关闭其他标签页", isDisabled: readerDocuments.count < 2) {
                        closeOtherDocuments(keeping: activeID)
                    })
                }
                closeItems.append(MN4PopoverMenuItem(id: "close.all", title: "关闭全部标签页", isDestructive: true, isDisabled: readerDocuments.isEmpty) {
                    let documentIDs = readerDocuments.map(\.id)
                    for documentID in documentIDs {
                        store.closeReaderDocument(documentID)
                    }
                })
                sections.append(MN4PopoverMenuSection(id: "closeActions", items: closeItems))
                return sections
            }
        ) {
            MN4ToolbarVectorIcon(.docTabList, size: 15, lineWidth: 1.5)
                .foregroundStyle(store.palette.secondaryText.color)
                .frame(width: 30, height: 28)
        }
        .help("已打开的文档")
        .accessibilityLabel("已打开的文档")
        .accessibilityIdentifier("document.tabs.list")
    }

    private func documentTab(_ document: MarginDocument, tabWidth: CGFloat) -> some View {
        let palette = store.palette
        let isActive = store.activeDocument?.id == document.id
        return HStack(spacing: 0) {
            Button {
                store.selectReaderDocument(document.id)
            } label: {
                HStack(spacing: 7) {
                    Group {
                        if palette.isDark {
                            ZStack {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                                VStack(alignment: .leading, spacing: 2.5) {
                                    RoundedRectangle(cornerRadius: 0.75)
                                        .fill(palette.secondaryText.withOpacity(0.68).color)
                                        .frame(width: 8, height: 1.5)
                                    RoundedRectangle(cornerRadius: 0.75)
                                        .fill(palette.secondaryText.withOpacity(0.45).color)
                                        .frame(width: 10, height: 1.25)
                                    RoundedRectangle(cornerRadius: 0.75)
                                        .fill(palette.secondaryText.withOpacity(0.45).color)
                                        .frame(width: 7, height: 1.25)
                                }
                            }
                        } else {
                            LibraryDocumentCoverView(
                                document: document,
                                palette: palette,
                                mediaDirectoryURL: store.database.mediaDirectoryURL
                            )
                            .overlay(
                                store.theme == .softGray
                                    ? palette.subtleSurface.withOpacity(0.32).color
                                    : Color.clear
                            )
                        }
                    }
                    .frame(width: 16, height: 22)
                    .background(palette.subtleSurface.color)
                    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .strokeBorder(
                                palette.cardBorder.color.opacity(palette.isDark ? 0.9 : 0.75),
                                lineWidth: MarginTokens.Stroke.hairline
                            )
                    }
                    .accessibilityHidden(true)
                    Text(document.title)
                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 10)
                .padding(.trailing, 3)
                .frame(width: max(110, tabWidth - 27))
                .frame(height: MarginTokens.docTabBarHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive ? palette.primaryText.color : palette.secondaryText.color)
            .workspacePointingHand()
            .help(document.title)
            .accessibilityLabel(document.title)
            .accessibilityValue(isActive ? "当前文档" : "已打开文档")
            .accessibilityIdentifier("document.tab.select.\(document.id)")
            Button {
                store.closeReaderDocument(document.id)
            } label: {
                MarginMN4Icon(.closeCross, size: 9, lineWidth: 1.25)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(hoveredCloseTabID == document.id ? palette.hoverFill.color : .clear)
                )
                .frame(width: 26, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(hoveredCloseTabID == document.id ? palette.primaryText.color : palette.secondaryText.color)
            .opacity((hoveredTabID == document.id || hoveredCloseTabID == document.id) ? 1.0 : (isActive ? 0.72 : 0.0))
            .animation(MarginTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion), value: hoveredTabID == document.id)
            .onHover { hovering in
                hoveredCloseTabID = hovering ? document.id : (hoveredCloseTabID == document.id ? nil : hoveredCloseTabID)
            }
            .workspacePointingHand()
            .help("关闭 \(document.title)")
            .accessibilityLabel("关闭 \(document.title)")
            .accessibilityIdentifier("document.tab.close.\(document.id)")
            Rectangle()
                .fill(palette.divider.color)
                .frame(width: MarginTokens.Stroke.hairline, height: 18)
                .accessibilityHidden(true)
        }
        .onHover { hovering in
            hoveredTabID = hovering ? document.id : (hoveredTabID == document.id ? nil : hoveredTabID)
        }
        .background {
            if isActive {
                UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                    .fill(palette.cardBackground.color)
                    .overlay {
                        UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                            .strokeBorder(palette.divider.color.opacity(0.7), lineWidth: MarginTokens.Stroke.hairline)
                    }
                    .padding(.top, 2)
                    .allowsHitTesting(false)
            } else if hoveredTabID == document.id {
                UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                    .fill(palette.hoverFill.color.opacity(0.7))
                    .padding(.top, 2)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            Button("关闭文档") {
                store.closeReaderDocument(document.id)
            }
            Button("关闭其他文档") {
                closeOtherDocuments(keeping: document.id)
            }
            .disabled(readerDocuments.count < 2)
            Button("关闭右侧标签页") {
                closeDocuments(after: document.id)
            }
            .disabled(readerDocuments.last?.id == document.id)
            Divider()
            Button("向左移动标签页") { moveTab(document.id, offset: -1) }
                .disabled(readerDocuments.first?.id == document.id)
            Button("向右移动标签页") { moveTab(document.id, offset: 1) }
                .disabled(readerDocuments.last?.id == document.id)
        }
        .overlay(alignment: .leading) {
            if targetedDocumentTabID == document.id {
                Rectangle()
                    .fill(palette.accent.color)
                    .frame(width: 2)
                    .padding(.vertical, 4)
                    .allowsHitTesting(false)
            }
        }
        .onDrag {
            if document.format == .pdf, document.pageCount > 0,
               NSApp.currentEvent?.modifierFlags.contains(.option) == true {
                let range = VirtualPDFSelection(documentID: document.id, firstPage: 0, lastPage: document.pageCount - 1)
                return range.dragProvider()
            }
            return NSItemProvider(object: (Self.tabDragPrefix + document.id) as NSString)
        }
        .onDrop(of: [VirtualPDFSelection.dragType, .plainText], isTargeted: Binding(
            get: { targetedDocumentTabID == document.id },
            set: { isTargeted in
                if isTargeted { targetedDocumentTabID = document.id }
                else if targetedDocumentTabID == document.id { targetedDocumentTabID = nil }
            }
        )) { providers in
            if document.format == .pdf,
               store.acceptVirtualPDFDrop(providers, mode: .append(document.id)) { return true }
            guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
            let prefix = Self.tabDragPrefix
            provider.loadObject(ofClass: NSString.self) { value, _ in
                guard let text = value as? String, text.hasPrefix(prefix) else { return }
                let sourceID = String(text.dropFirst(prefix.count))
                Task { @MainActor in
                    guard store.isDocumentReaderVisible, sourceID != document.id else { return }
                    store.moveReaderDocument(sourceID, before: document.id)
                }
            }
            return true
        }
    }

    private func moveTab(_ documentID: String, offset: Int) {
        guard let index = readerDocuments.firstIndex(where: { $0.id == documentID }) else { return }
        let neighborIndex = index + offset
        guard readerDocuments.indices.contains(neighborIndex) else { return }
        let neighborID = readerDocuments[neighborIndex].id
        if offset < 0 {
            store.moveReaderDocument(documentID, before: neighborID)
        } else {
            store.moveReaderDocument(documentID, after: neighborID)
        }
    }

    private var documentPicker: some View {
        let palette = store.palette
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("打开文档")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    isDocumentPickerPresented = false
                } label: {
                    MarginMN4Icon(.closeCross, size: 12)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
                .accessibilityLabel("关闭文档列表")
            }
            HStack(spacing: 7) {
                MarginMN4Icon(.search, size: 13)
                    .foregroundStyle(palette.secondaryText.color)
                TextField("搜索文档", text: $documentSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(8)
            .background(palette.subtleSurface.color, in: RoundedRectangle(cornerRadius: 6))
            ScrollView {
                LazyVStack(spacing: 2) {
                    if availableDocuments.isEmpty {
                        Text(documentSearchText.isEmpty ? "暂无文档，可从文件导入。" : "没有找到匹配文档")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(maxWidth: .infinity, minHeight: 82)
                    } else {
                        ForEach(availableDocuments) { document in
                            Button {
                                isDocumentPickerPresented = false
                                store.openDocument(document)
                            } label: {
                                HStack(spacing: 8) {
                                    MarginMN4Icon(iconKind(for: document), size: 16)
                                        .foregroundStyle(palette.secondaryText.color)
                                    Text(document.title)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    if store.openReaderDocuments.contains(where: { $0.id == document.id }) {
                                        MarginMN4Icon(.checkmark, size: 12)
                                            .foregroundStyle(palette.accent.color)
                                    }
                                }
                                .font(.system(size: 12))
                                .padding(.horizontal, 8)
                                .frame(height: 34)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .workspacePointingHand()
                            .accessibilityIdentifier("document.open.\(document.id)")
                        }
                    }
                }
            }
            .frame(minHeight: 100, maxHeight: 310)
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
            Button {
                isDocumentPickerPresented = false
                isFileImporterPresented = true
            } label: {
                HStack(spacing: 7) {
                    MarginMN4Icon(.importDocument, size: 15)
                    Text("从文件导入…")
                    Spacer()
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
            .foregroundStyle(palette.accent.color)
            .disabled(isImporting)
            .accessibilityIdentifier("document.import")
        }
        .padding(14)
        .frame(width: 340)
        .foregroundStyle(palette.primaryText.color)
        .mn4PopoverChrome(palette: palette)
    }

    private func iconKind(for document: MarginDocument) -> MarginMN4IconKind {
        switch document.format {
        case .epub: return .libraryGuide
        case .image: return .imagePhoto
        case .media: return .play
        case .pdf, .markdown: return .singleDocument
        }
    }

    private func closeOtherDocuments(keeping documentID: String) {
        let otherIDs = readerDocuments.map(\.id).filter { $0 != documentID }
        store.selectReaderDocument(documentID)
        for otherID in otherIDs {
            store.closeReaderDocument(otherID)
        }
    }

    private func closeDocuments(after documentID: String) {
        let documentIDs = readerDocuments.map(\.id)
        guard let index = documentIDs.firstIndex(of: documentID) else { return }
        for closingID in documentIDs.dropFirst(index + 1) {
            store.closeReaderDocument(closingID)
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            importDocuments(urls)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                store.showToast("导入文档失败：\(error.localizedDescription)")
            }
        }
    }

    private func importDocuments(_ urls: [URL]) {
        // The importer reports unsupported selections alongside partial successes.
        let urls = urls.filter(\.isFileURL)
        guard !urls.isEmpty, !isImporting, store.isDocumentReaderVisible else { return }
        let originRoute = store.activeRoute
        let originRevision = navigationRevision
        let folderID = store.selectedFolderID
        isImporting = true
        importTask = Task { @MainActor in
            let accessedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer {
                for url in accessedURLs { url.stopAccessingSecurityScopedResource() }
                isImporting = false
                importTask = nil
            }
            let documents = await store.importDocumentsInBackground(
                urls: urls, intoFolderID: folderID
            )
            store.libraryIndexPendingEPUBDocuments(documents)
            guard !Task.isCancelled,
                  store.activeRoute == originRoute,
                  navigationRevision == originRevision,
                  let first = documents.first else { return }
            for document in documents {
                store.openDocument(document)
            }
            store.selectReaderDocument(first.id)
        }
    }

    private func handlePresentationRequest(_ request: MarginUIPresentationRequest) -> Bool {
        guard store.isDocumentReaderVisible,
              request.studySetID == nil,
              request.documentID == nil || request.documentID == store.activeDocument?.id else {
            return false
        }
        switch request.surface {
        case .appearance:
            if request.isPresented {
                attachDocument = nil
                isDocumentPickerPresented = false
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = false
            }
            isThemePopoverPresented = request.isPresented
        case .omniSearch:
            if request.isPresented {
                isThemePopoverPresented = false
                isDocumentPickerPresented = false
                store.isShortcutHUDPresented = false
            }
            store.isOmniSearchPresented = request.isPresented
        default:
            return false
        }
        return true
    }
}


/// The snapshot collector reads this native view's real laid-out bounds.
private struct DocumentReaderWorkspaceBoundsMarker: NSViewRepresentable {
    var identifier: String = "document.workspace"
    var label: String = "文档工作区"

    func makeNSView(context: Context) -> NSView {
        let view = BoundsView()
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel(label)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class BoundsView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}


/// Returns the same content used by the document route's live presentations.
/// The caller owns route preparation and the native offscreen surface host.
@MainActor
enum DocumentReaderSnapshotFactory {
    static let supportedSceneIDs: [String] = [
        "document-reader-appearance",
        "document-reader-attach-study-set",
        "document-reader-attach-new-study-set",
        "document-reader-open-document",
        "document-reader-virtual-pdf-editor",
        "document-reader-library-sidebar"
    ]

    static func make(sceneID: String, store: MarginWorkspaceStore) -> AnyView? {
        guard case .documentReader(let documentID) = store.activeRoute,
              store.activeStudySet == nil,
              let document = store.activeDocument,
              document.id == documentID, !document.isTrashed else { return nil }
        switch sceneID {
        case "document-reader-appearance":
            return AnyView(ThemeAppearancePopoverView(store: store, initiallyExpanded: true))
        case "document-reader-attach-study-set", "document-reader-attach-new-study-set":
            return AnyView(DocumentReaderAttachStudySetSheet.snapshotView(
                store: store,
                document: document,
                createsNewStudySet: sceneID == "document-reader-attach-new-study-set"
            ))
        case "document-reader-open-document":
            return AnyView(DocumentReaderWorkspaceView.documentPickerSnapshot(store: store))
        case "document-reader-virtual-pdf-editor":
            let selection = VirtualPDFSelection(
                documentID: document.id,
                firstPage: 0,
                lastPage: max(0, min(document.pageCount - 1, 2))
            )
            return AnyView(
                VirtualPDFEditorView(
                    store: store,
                    request: VirtualPDFEditorRequest(mode: .create, selection: selection)
                )
            )
        case "document-reader-library-sidebar":
            return AnyView(DocumentReaderLibrarySidebarView(
                store: store,
                isImporting: false,
                onImport: {},
                onClose: {}
            )
            .frame(width: 276, height: 560))
        default:
            return nil
        }
    }
}
