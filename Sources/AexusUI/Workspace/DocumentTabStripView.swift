import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AexusCore

private extension DocumentFormat {
    var tabIconKind: ReaderIconKind {
        switch self {
        case .epub: return .libraryGuide
        case .pdf, .markdown: return .singleDocument
        case .image: return .imagePhoto
        case .media: return .play
        }
    }
}

@MainActor
private func readerCurrentStudySet(in store: AexusWorkspaceStore) -> StudySet? {
    guard case let .studySet(studySetID) = store.activeRoute,
          let studySet = store.activeStudySet,
          studySet.id == studySetID,
          !studySet.isTrashed else { return nil }
    return studySet
}

@MainActor
func readerSelectPrimaryDocument(_ document: AexusDocument, in store: AexusWorkspaceStore) {
    guard let studySet = readerCurrentStudySet(in: store),
          studySet.documentIDs.contains(document.id),
          store.mountedDocuments.contains(where: { $0.id == document.id && !$0.isTrashed }) else { return }
    let previousPrimaryID = store.activeDocument?.id
    let wasReference = store.secondaryReferenceDocumentID == document.id
    let synchronizedPage = wasReference && store.attachedNotebookComparison != nil
        ? store.readerPageIndex(for: document.id) : nil
    store.selectMountedDocument(document.id)
    guard wasReference, store.activeDocument?.id == document.id else { return }
    if let synchronizedPage { store.updateDocumentProgress(documentID: document.id, pageIndex: synchronizedPage) }
    if let previousPrimaryID,
       previousPrimaryID != document.id,
       studySet.documentIDs.contains(previousPrimaryID),
       store.mountedDocuments.contains(where: { $0.id == previousPrimaryID && !$0.isTrashed }) {
        store.secondaryReferenceDocumentID = previousPrimaryID
    } else {
        store.secondaryReferenceDocumentID = nil
    }
}

@MainActor
func readerSelectPrimaryDocument(id documentID: String, in store: AexusWorkspaceStore) {
    guard let document = store.mountedDocuments.first(where: { $0.id == documentID && !$0.isTrashed }) else { return }
    readerSelectPrimaryDocument(document, in: store)
}

@MainActor
func readerRevealDocumentPane(in store: AexusWorkspaceStore) {
    guard let studySet = readerCurrentStudySet(in: store) else { return }
    switch studySet.viewMode {
    case .outlineOnly:
        store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
    case .mindMapOnly, .reviewMode:
        store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
    case .docOnly, .splitDocAndMindMap, .splitDocAndOutline:
        break
    }
}

@MainActor
@discardableResult
func readerSelectReferenceDocument(id documentID: String, in store: AexusWorkspaceStore) -> Bool {
    guard let studySet = readerCurrentStudySet(in: store),
          let primaryID = store.activeDocument?.id,
          store.activeDocument?.isTrashed == false,
          primaryID != documentID,
          studySet.documentIDs.contains(primaryID),
          studySet.documentIDs.contains(documentID),
          store.mountedDocuments.contains(where: { $0.id == primaryID && !$0.isTrashed }),
          store.mountedDocuments.contains(where: { $0.id == documentID && !$0.isTrashed }) else {
        return false
    }
    store.secondaryReferenceDocumentID = documentID
    readerRevealDocumentPane(in: store)
    return true
}

/// Returns false when comparison needs an explicit document choice.
@MainActor
public func readerToggleDocumentComparison(in store: AexusWorkspaceStore) -> Bool {
    guard let studySet = readerCurrentStudySet(in: store) else { return false }
    if store.secondaryReferenceDocumentID != nil {
        store.secondaryReferenceDocumentID = nil
        return true
    }
    guard let primaryID = store.activeDocument?.id,
          store.activeDocument?.isTrashed == false,
          studySet.documentIDs.contains(primaryID),
          store.mountedDocuments.contains(where: { $0.id == primaryID && !$0.isTrashed }) else {
        return false
    }
    if let pair = studySet.attachedNotebook(forSource: primaryID) ?? studySet.attachedNotebook(forNotebook: primaryID) {
        let referenceID = primaryID == pair.sourceDocumentID ? pair.notebookDocumentID : pair.sourceDocumentID
        if readerSelectReferenceDocument(id: referenceID, in: store) { return true }
    }
    guard let other = store.mountedDocuments.first(where: {
        $0.id != primaryID && !$0.isTrashed && studySet.documentIDs.contains($0.id)
    }) else { return false }
    return readerSelectReferenceDocument(id: other.id, in: store)
}

@MainActor
private func toggleDocumentSmartCrop(_ targetDoc: AexusDocument, in store: AexusWorkspaceStore) {
    guard let doc = store.mountedDocuments.first(where: { $0.id == targetDoc.id })
        ?? store.documents.first(where: { $0.id == targetDoc.id }),
          !doc.isTrashed, doc.format == .pdf else { return }
    let documentID = doc.id
    let enabled = !doc.smartCropEnabled
    Task { @MainActor in
        _ = await store.updateDocumentSmartCrop(documentID: documentID, enabled: enabled)
    }
}

// MARK: - Document Tabs Aligned Directly Above the Reader

@MainActor
public struct DocumentTabStripView: View {
    @ObservedObject public var store: AexusWorkspaceStore
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAttachPopoverPresented = false
    @State private var isDocumentListPresented = false
    @State private var isManagingDocuments = false
    @State private var documentListSearchText = ""
    @State private var isPageJumpPresented = false
    @State private var draggedDocID: String?
    // Closing a tab is presentation state; it must not remove the document from its study set.
    @State private var closedDocumentIDs: Set<String> = []
    private let documentListContentOnly: Bool

    // One shared subbar height keeps the reader and mind-map viewports on the same baseline.
    public static let stripHeight: CGFloat = AexusTokens.mindMapSubToolbarHeight

    private static let zoomRange: ClosedRange<Double> = {
        let definition = try? AexusPreferenceCatalog.definition(for: "reader.zoom")
        return (definition?.minimum ?? 0.25)...(definition?.maximum ?? 5.0)
    }()

    public init(store: AexusWorkspaceStore) {
        self.store = store
        self.documentListContentOnly = false
    }

    private init(store: AexusWorkspaceStore, documentListContentOnly: Bool) {
        self.store = store
        self.documentListContentOnly = documentListContentOnly
    }

    /// Mount the existing owner so the live list's State and bindings are installed.
    @MainActor
    static func documentListSnapshot(store: AexusWorkspaceStore) -> DocumentTabStripView {
        DocumentTabStripView(store: store, documentListContentOnly: true)
    }

    private var availableDocuments: [AexusDocument] {
        guard let studySet = readerCurrentStudySet(in: store) else { return [] }
        return store.mountedDocuments.filter { !$0.isTrashed && studySet.documentIDs.contains($0.id) }
    }

    private var visibleDocuments: [AexusDocument] {
        availableDocuments.filter { !closedDocumentIDs.contains($0.id) }
    }

    private var isBiDocComparing: Bool {
        store.secondaryReferenceDocumentID != nil
    }

    public var body: some View {
        if documentListContentOnly {
            documentListPopover(palette: store.palette)
        } else {
            documentTabStripContent
        }
    }

    @ViewBuilder
    private var documentTabStripContent: some View {
        let palette = store.palette
        let documents = visibleDocuments

        ZStack(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            HStack(spacing: 0) {
                readingModeMenu(palette: palette)
                    .padding(.leading, 3)
                    .padding(.trailing, 2)

                if let study = readerCurrentStudySet(in: store), let document = store.activeDocument, document.format == .pdf {
                    AttachedNotebookControls(store: store, study: study, document: document)
                }

                GeometryReader { geometry in
                    let separatorWidth = CGFloat(max(0, documents.count - 1)) * AexusTokens.Stroke.hairline
                    let availableWidth = max(0, geometry.size.width - separatorWidth)
                    let idealWidth = availableWidth / CGFloat(max(1, documents.count))
                    let boundedWidth = min(214, max(112, idealWidth))
                    let scale = max(1, displayScale)
                    let fittedWidth = max(112, (boundedWidth * scale).rounded(.down) / scale)

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .bottom, spacing: 0) {
                                ForEach(Array(documents.enumerated()), id: \.element.id) { index, document in
                                    let isActive = store.activeDocument?.id == document.id
                                    ReaderDocumentTabItemView(
                                        store: store,
                                        document: document,
                                        isActive: isActive,
                                        isSecondaryRef: store.secondaryReferenceDocumentID == document.id,
                                        canDetachFromSet: true,
                                        palette: palette,
                                        tabWidth: fittedWidth,
                                        onClose: { closeDocumentTab(document.id) }
                                    )
                                    .id(document.id)
                                    .onDrag { tabDragProvider(for: document) }
                                    .onDrop(
                                        of: [DocumentTabDragPayload.contentType, VirtualPDFSelection.dragType],
                                        delegate: DocumentTabDropReorderDelegate(
                                            targetDocID: document.id,
                                            draggedDocID: $draggedDocID,
                                            store: store
                                        )
                                    )

                                    if index < documents.count - 1 {
                                        let nextActive = store.activeDocument?.id == documents[index + 1].id
                                        Rectangle()
                                            .fill((isActive || nextActive) ? Color.clear : palette.divider.color)
                                            .frame(width: AexusTokens.Stroke.hairline, height: 16)
                                            .padding(.bottom, (Self.stripHeight - 16) * 0.5)
                                    }
                                }
                            }
                            .frame(height: Self.stripHeight, alignment: .bottom)
                        }
                        .onAppear {
                            if let documentID = store.activeDocument?.id {
                                // A reopened reader can keep the same active document ID.
                                closedDocumentIDs.remove(documentID)
                                proxy.scrollTo(documentID, anchor: .center)
                            }
                        }
                        .onChange(of: store.activeDocument?.id) { _, documentID in
                            guard let documentID else { return }
                            // A document selected from search or the sidebar becomes a visible tab again.
                            closedDocumentIDs.remove(documentID)
                            withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion)) {
                                proxy.scrollTo(documentID, anchor: .center)
                            }
                        }
                    }
                }
                .frame(minWidth: 96, maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.stripHeight)
                .layoutPriority(1)

                Button {
                    isManagingDocuments = false
                    if !isDocumentListPresented { documentListSearchText = "" }
                    isDocumentListPresented.toggle()
                } label: {
                    ReaderToolbarVectorIcon(.docTabList, size: 18, lineWidth: 1.50)
                        .frame(width: 28, height: 26)
                }
                .buttonStyle(WorkspaceToolbarButtonStyle(
                    isSelected: isDocumentListPresented,
                    palette: palette,
                    cornerRadius: 4,
                    horizontalPadding: 0,
                    height: 26
                ))
                .accessibilityIdentifier("study.docStrip.documentList")
                .accessibilityLabel("学习集文档列表")
                .help("切换、重新打开和管理学习集文档")
                .popover(isPresented: $isDocumentListPresented, arrowEdge: .bottom) {
                    documentListPopover(palette: palette)
                }

                Button {
                    isAttachPopoverPresented.toggle()
                } label: {
                    ReaderIcon(.plus, size: 18, lineWidth: 1.50)
                        .frame(width: 28, height: 26)
                }
                .buttonStyle(WorkspaceToolbarButtonStyle(
                    isSelected: isAttachPopoverPresented,
                    palette: palette,
                    cornerRadius: 4,
                    horizontalPadding: 0,
                    height: 26
                ))
                .accessibilityIdentifier("study.docStrip.addDoc")
                .help("添加文档到学习集")
                .onDrop(of: [VirtualPDFSelection.dragType], isTargeted: nil) { providers in
                    store.acceptVirtualPDFDrop(providers, mode: .create) {
                        isAttachPopoverPresented = false
                    }
                }
                .popover(isPresented: $isAttachPopoverPresented, arrowEdge: .bottom) {
                    AttachStudyDocumentPopover(store: store, isPresented: $isAttachPopoverPresented)
                }

                if store.activeDocument?.format != .media {
                    finderControls(palette: palette)
                        .padding(.trailing, 3)
                }
            }
            .frame(height: Self.stripHeight)
        }
        .frame(height: Self.stripHeight)
        .background(palette.docTabStripBackground.color)
        .popover(isPresented: $isPageJumpPresented, arrowEdge: .bottom) {
            WorkspacePageJumpPopover(store: store, isPresented: $isPageJumpPresented)
        }
        .onChange(of: store.activeRoute) { _, _ in
            closedDocumentIDs.removeAll()
            draggedDocID = nil
            isDocumentListPresented = false
            isAttachPopoverPresented = false
            isPageJumpPresented = false
            isManagingDocuments = false
            documentListSearchText = ""
        }
        .onChange(of: store.activeDocument?.id) { _, _ in
            isPageJumpPresented = false
        }
        .onChange(of: store.activeStudySet?.viewMode) { _, mode in
            guard let mode else { return }
            switch mode {
            case .docOnly, .splitDocAndMindMap, .splitDocAndOutline:
                if let documentID = store.activeDocument?.id {
                    closedDocumentIDs.remove(documentID)
                }
            case .mindMapOnly, .outlineOnly, .reviewMode:
                break
            }
        }
        .onChange(of: store.mountedDocuments.map(\.id)) { _, documentIDs in
            closedDocumentIDs.formIntersection(Set(documentIDs))
        }
        .onChange(of: store.secondaryReferenceDocumentID) { _, documentID in
            guard let documentID else { return }
            // Reopening a comparison document also restores its tab.
            closedDocumentIDs.remove(documentID)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.docTabStrip")
    }

    private func tabDragProvider(for document: AexusDocument) -> NSItemProvider {
        if document.format == .pdf, document.pageCount > 0,
           NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            let range = VirtualPDFSelection(documentID: document.id, firstPage: 0, lastPage: document.pageCount - 1)
            return range.dragProvider()
        }
        draggedDocID = document.id
        return DocumentTabDragPayload.provider(for: document.id)
    }

    private var hasReaderDocument: Bool {
        guard let documentID = store.activeDocument?.id else { return false }
        return availableDocuments.contains { $0.id == documentID }
    }

    private var supportsPagedReading: Bool {
        guard hasReaderDocument, let document = store.activeDocument else { return false }
        switch document.format {
        case .pdf, .epub, .markdown: return true
        case .image, .media: return false
        }
    }

    private var supportsTwoPageReading: Bool {
        guard hasReaderDocument, let format = store.activeDocument?.format else { return false }
        return format == .pdf || format == .epub
    }

    private var effectiveReadingMode: ReaderDisplayMode {
        guard supportsPagedReading else { return .continuous }
        if !supportsTwoPageReading, store.readerDisplayMode == .twoPage {
            return .singlePage
        }
        return store.readerDisplayMode
    }

    private func readingModeTitle(_ mode: ReaderDisplayMode) -> String {
        switch mode {
        case .continuous: return "竖向阅读"
        case .singlePage: return "翻页阅读"
        case .twoPage: return "双页模式"
        }
    }

    private var compactReadingModeTitle: String {
        switch effectiveReadingMode {
        case .continuous: return "竖向"
        case .singlePage: return "翻页"
        case .twoPage: return "双页"
        }
    }

    private var readingModeMenuItems: some View {
        ForEach(ReaderDisplayMode.allCases, id: \.self) { mode in
            Toggle(isOn: Binding(
                get: { effectiveReadingMode == mode },
                set: { selected in
                    guard selected, supportsPagedReading,
                          mode != .twoPage || supportsTwoPageReading else { return }
                    store.readerDisplayMode = mode
                }
            )) {
                Text(readingModeTitle(mode))
            }
            .disabled(!supportsPagedReading || (mode == .twoPage && !supportsTwoPageReading))
            .accessibilityIdentifier("study.docStrip.readingMode.\(mode.rawValue)")
        }
    }

    private func readingModeMenu(palette: AexusThemePalette) -> some View {
        Button {
            if !readerToggleDocumentComparison(in: store) {
                isDocumentListPresented = true
            }
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 14, weight: .regular))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: isBiDocComparing,
            palette: palette,
            cornerRadius: 4,
            horizontalPadding: 0,
            height: 26
        ))
        .contextMenu {
            readingModeMenuItems
        }
        .disabled(!hasReaderDocument)
        .accessibilityLabel(isBiDocComparing ? "关闭双文对照" : "开启双文对照")
        .accessibilityValue(readingModeTitle(effectiveReadingMode))
        .accessibilityIdentifier("study.docStrip.readingMode")
        .help(isBiDocComparing ? "关闭双文对照（右键切换翻页模式）" : "双文分屏对照（右键切换翻页模式）")
    }

    private func finderControls(palette: AexusThemePalette) -> some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: reduceMotion)) {
                    store.isLeftDrawerOpen.toggle()
                }
            } label: {
                ReaderIcon(.sidebarToggleWithMenu, size: 18, lineWidth: 1.50)
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                isSelected: store.isLeftDrawerOpen,
                palette: palette,
                cornerRadius: 4,
                horizontalPadding: 0,
                height: 26
            ))
            .accessibilityLabel(store.isLeftDrawerOpen ? "隐藏页面查找器" : "显示页面查找器")
            .accessibilityValue(store.isLeftDrawerOpen ? store.activeDrawerTab.displayTitle : "已隐藏")
            .accessibilityIdentifier("study.docStrip.tocToggle")
            .help("页面查找器 (⌘0)")

            ReaderCustomPopoverButton(
                palette: palette,
                arrowEdge: .bottom,
                minWidth: 180,
                isDisabled: !hasReaderDocument,
                sections: {
                    [
                        ReaderPopoverMenuSection(id: "tabs", items: ReaderDrawerTab.allCases.map { tab in
                            ReaderPopoverMenuItem(
                                id: "study.finder.\(tab.rawValue)",
                                title: tab.displayTitle,
                                isSelected: store.isLeftDrawerOpen && store.activeDrawerTab == tab,
                                accessibilityIdentifier: "study.docStrip.finder.\(tab.rawValue)"
                            ) {
                                guard hasReaderDocument else { return }
                                withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: reduceMotion)) {
                                    store.activeDrawerTab = tab
                                    store.isLeftDrawerOpen = true
                                }
                            }
                        }),
                        ReaderPopoverMenuSection(id: "toggle", items: [
                            ReaderPopoverMenuItem(id: "study.finder.toggle", title: store.isLeftDrawerOpen ? "隐藏页面查找器" : "显示页面查找器") {
                                withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: reduceMotion)) {
                                    store.isLeftDrawerOpen.toggle()
                                }
                            }
                        ])
                    ]
                }
            ) {
                ReaderIcon(.chevronDown, size: 8, lineWidth: 1.4)
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 16, height: 26)
            }
            .accessibilityLabel("选择页面查找器内容")
            .accessibilityIdentifier("study.docStrip.finderMenu")
            .help(ReaderDrawerTab.allCases.map(\.displayTitle).joined(separator: "、"))
        }
        .disabled(!hasReaderDocument)
    }

    private func documentListPopover(palette: AexusThemePalette) -> some View {
        let allDocuments = availableDocuments
        let query = documentListSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let documents = allDocuments.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("学习集：\(store.activeStudySet?.title ?? "文档")")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(isManagingDocuments ? "完成" : "管理") {
                    withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion)) {
                        isManagingDocuments.toggle()
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(isManagingDocuments ? palette.accent.color : palette.secondaryText.color)
                .workspacePointingHand()
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(palette.docTabStripBackground.color)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            HStack(spacing: 7) {
                ReaderIcon(.search, size: 13, lineWidth: 1.4)
                    .foregroundStyle(palette.secondaryText.color)
                TextField("搜索学习集文档", text: $documentListSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .accessibilityIdentifier("study.docStrip.documentSearch")
                    .onSubmit {
                        guard let document = documents.first else { return }
                        closedDocumentIDs.remove(document.id)
                        readerSelectPrimaryDocument(document, in: store)
                        readerRevealDocumentPane(in: store)
                        isDocumentListPresented = false
                    }
                if !documentListSearchText.isEmpty {
                    Button {
                        documentListSearchText = ""
                    } label: {
                        ReaderIcon(.closeCross, size: 10)
                            .frame(width: 22, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除文档搜索")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            ScrollView(.vertical, showsIndicators: documents.count > 8) {
                LazyVStack(spacing: 0) {
                    if documents.isEmpty {
                        Text(query.isEmpty ? "学习集暂未关联文档" : "没有找到匹配文档")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    } else {
                        ForEach(documents) { document in
                            documentListRow(
                                document,
                                index: allDocuments.firstIndex(where: { $0.id == document.id }) ?? 0,
                                count: allDocuments.count,
                                palette: palette
                            )
                        }
                    }
                }
            }
            .frame(height: min(288, CGFloat(max(1, documents.count)) * 36))

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            HStack(spacing: 12) {
                Button("打开全部标签页") {
                    closedDocumentIDs.removeAll()
                }
                .buttonStyle(.plain)
                .disabled(closedDocumentIDs.isEmpty)
                .foregroundStyle(palette.secondaryText.color)
                Spacer(minLength: 0)
                documentSettingsMenu(palette: palette)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 12)
            .frame(height: 34)
        }
        .frame(width: 380)
        .background(palette.cardBackground.color)
        .readerPopoverChrome(palette: palette)
    }

    private func documentListRow(
        _ document: AexusDocument,
        index: Int,
        count: Int,
        palette: AexusThemePalette
    ) -> some View {
        let isActive = store.activeDocument?.id == document.id

        return HStack(spacing: 0) {
            Button {
                closedDocumentIDs.remove(document.id)
                readerSelectPrimaryDocument(document, in: store)
                readerRevealDocumentPane(in: store)
                isDocumentListPresented = false
            } label: {
                HStack(spacing: 9) {
                    LibraryDocumentCoverView(
                        document: document,
                        palette: palette,
                        cornerRadius: 1,
                        mediaDirectoryURL: store.database.mediaDirectoryURL
                    )
                    .colorMultiply(palette.isDark ? Color(white: 0.62) : (store.theme == .softGray ? Color(white: 0.86) : .white))
                    .frame(width: 16, height: 22)
                    .background(palette.subtleSurface.color)
                    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .strokeBorder(palette.cardBorder.color.opacity(0.85), lineWidth: 0.5)
                    }
                    .accessibilityHidden(true)

                    Text(document.title)
                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if closedDocumentIDs.contains(document.id) {
                        Text("已关闭")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.mutedText.color)
                    }

                    Text("\(max(1, document.pageCount))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(palette.secondaryText.color)
                        .accessibilityLabel("\(max(1, document.pageCount)) \(document.format == .epub ? "章" : "页")")

                    ReaderIcon(.checkmark, size: 13, lineWidth: 1.50)
                        .foregroundStyle(palette.accent.color)
                        .opacity(isActive ? 1 : 0)
                        .frame(width: 14)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
            .help(document.title)

            if isManagingDocuments {
                HStack(spacing: 0) {
                    Button {
                        moveDocument(document.id, by: -1)
                    } label: {
                        ReaderIcon(.chevronUp, size: 12, lineWidth: 1.50)
                            .frame(width: 22, height: 26)
                    }
                    .disabled(index == 0)
                    .help("前移文档")

                    Button {
                        moveDocument(document.id, by: 1)
                    } label: {
                        ReaderIcon(.chevronDown, size: 12, lineWidth: 1.50)
                            .frame(width: 22, height: 26)
                    }
                    .disabled(index == count - 1)
                    .help("后移文档")
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.secondaryText.color)
                .padding(.trailing, 8)
            }
        }
        .background(isActive ? palette.accent.withOpacity(0.06).color : Color.clear)
        .onDrag {
            draggedDocID = document.id
            return DocumentTabDragPayload.provider(for: document.id)
        }
        .onDrop(
            of: [DocumentTabDragPayload.contentType],
            delegate: DocumentTabDropReorderDelegate(
                targetDocID: document.id,
                draggedDocID: $draggedDocID,
                store: store
            )
        )
    }

    private func documentSettingsMenu(palette: AexusThemePalette) -> some View {
        ReaderCustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 220,
            sections: {
                var sections: [ReaderPopoverMenuSection] = []
                var posItems: [ReaderPopoverMenuItem] = [
                    ReaderPopoverMenuItem(id: "ds.back", title: "后退阅读位置", shortcut: "⌘[", iconKind: .chevronLeft, isDisabled: !store.canNavigateReadingBack) {
                        store.navigateReadingBack()
                    },
                    ReaderPopoverMenuItem(id: "ds.fwd", title: "前进阅读位置", shortcut: "⌘]", iconKind: .chevronRight, isDisabled: !store.canNavigateReadingForward) {
                        store.navigateReadingForward()
                    }
                ]
                if let document = store.activeDocument {
                    let totalPages = max(1, document.pageCount)
                    let currentPage = min(totalPages, max(1, store.activePageIndex + 1))
                    posItems.append(ReaderPopoverMenuItem(id: "ds.prev", title: document.format == .epub ? "上一章" : "上一页", isDisabled: currentPage <= 1) {
                        store.updateDocumentProgress(documentID: document.id, pageIndex: currentPage - 2)
                    })
                    posItems.append(ReaderPopoverMenuItem(id: "ds.jump", title: "\(document.format == .epub ? "跳转章节" : "跳转页码")… \(currentPage) / \(totalPages)", shortcut: "⌘G") {
                        isDocumentListPresented = false
                        isPageJumpPresented = true
                    })
                    posItems.append(ReaderPopoverMenuItem(id: "ds.next", title: document.format == .epub ? "下一章" : "下一页", isDisabled: currentPage >= totalPages) {
                        store.updateDocumentProgress(documentID: document.id, pageIndex: currentPage)
                    })
                    if document.format == .pdf {
                        posItems.append(ReaderPopoverMenuItem(id: "ds.reorganize", title: "重组书页…", systemImage: "doc.on.doc") {
                            store.virtualPDFEditorRequest = document.virtualPDF == nil
                                ? .init(mode: .create, selection: .init(documentID: document.id, firstPage: store.activePageIndex))
                                : .init(mode: .edit(document.id))
                        })
                        if document.virtualPDF != nil {
                            posItems.append(ReaderPopoverMenuItem(id: "ds.sourcePage", title: "打开来源页", systemImage: "arrow.up.right.square") {
                                store.jumpToVirtualPDFSource(document: document, pageIndex: store.activePageIndex)
                            })
                        }
                    }
                }
                sections.append(ReaderPopoverMenuSection(id: "pos", title: "阅读位置", items: posItems))

                let zoomItem = ReaderPopoverMenuItem(
                    id: "ds.zoom",
                    title: "缩放（\(Int(round(store.readerZoomScale * 100)))%）",
                    iconKind: .search,
                    children: [ReaderPopoverMenuSection(id: "zoom", items: [
                        ReaderPopoverMenuItem(id: "ds.zoomIn", title: "放大文档", shortcut: "⌘+", isDisabled: !hasReaderDocument || store.readerZoomScale >= Self.zoomRange.upperBound) {
                            store.readerZoomScale = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, round((store.readerZoomScale + 0.15) * 100) / 100))
                        },
                        ReaderPopoverMenuItem(id: "ds.zoomReset", title: "原始大小 (100%)", isDisabled: !hasReaderDocument) {
                            store.readerZoomScale = 1.0
                        },
                        ReaderPopoverMenuItem(id: "ds.zoomOut", title: "缩小文档", shortcut: "⌘-", isDisabled: !hasReaderDocument || store.readerZoomScale <= Self.zoomRange.lowerBound) {
                            store.readerZoomScale = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, round((store.readerZoomScale - 0.15) * 100) / 100))
                        }
                    ])]
                )
                var compareItems: [ReaderPopoverMenuItem] = [
                    ReaderPopoverMenuItem(id: "ds.compare.toggle", title: isBiDocComparing ? "关闭双文对照视图" : "开启双文对照视图") {
                        if !readerToggleDocumentComparison(in: store) {
                            isDocumentListPresented = false
                            isAttachPopoverPresented = true
                        }
                    }
                ]
                for document in availableDocuments.filter({ $0.id != store.activeDocument?.id }) {
                    compareItems.append(ReaderPopoverMenuItem(
                        id: "ds.compare.\(document.id)",
                        title: document.title,
                        isSelected: store.secondaryReferenceDocumentID == document.id
                    ) {
                        readerSelectReferenceDocument(id: document.id, in: store)
                    })
                }
                let compareItem = ReaderPopoverMenuItem(
                    id: "ds.compare",
                    title: "双文对照",
                    systemImage: "rectangle.split.2x1",
                    children: [ReaderPopoverMenuSection(id: "cmp", items: compareItems)]
                )
                sections.append(ReaderPopoverMenuSection(id: "submenus", items: [zoomItem, compareItem]))

                sections.append(ReaderPopoverMenuSection(id: "dir", title: "阅读方向", items: ReaderDisplayMode.allCases.map { mode in
                    ReaderPopoverMenuItem(
                        id: "ds.dir.\(mode.rawValue)",
                        title: readingModeTitle(mode),
                        isSelected: effectiveReadingMode == mode,
                        isDisabled: !supportsPagedReading || (mode == .twoPage && !supportsTwoPageReading)
                    ) {
                        guard supportsPagedReading, mode != .twoPage || supportsTwoPageReading else { return }
                        store.readerDisplayMode = mode
                    }
                }))

                if let document = store.activeDocument {
                    sections.append(ReaderPopoverMenuSection(id: "page", title: "页面与留白设置", items: [
                        ReaderPopoverMenuItem(
                            id: "ds.crop",
                            title: document.smartCropEnabled ? "已开启智能切除白边" : ReaderStrings.Theme.smartCropMargins,
                            iconKind: .cropTrim,
                            isSelected: document.smartCropEnabled,
                            isToggle: true,
                            isDisabled: document.format != .pdf
                        ) { toggleDocumentSmartCrop(document, in: store) },
                        ReaderPopoverMenuItem(
                            id: "ds.recall",
                            title: ReaderStrings.ExcerptBar.recallMaskOnDoc,
                            iconKind: .excerptRecallMask,
                            isSelected: store.recallMaskEnabled,
                            isToggle: true
                        ) { store.recallMaskEnabled.toggle() }
                    ]))
                }
                return sections
            }
        ) {
            HStack(spacing: 5) {
                Text("阅读设置")
                ReaderIcon(.ellipsis, size: 14, lineWidth: 1.50)
            }
            .foregroundStyle(palette.secondaryText.color)
            .frame(height: 26)
        }
        .accessibilityLabel("阅读位置、缩放、双文对照与显示设置")
    }

    private func closeDocumentTab(_ documentID: String) {
        guard readerCurrentStudySet(in: store)?.documentIDs.contains(documentID) == true else { return }
        let documents = visibleDocuments
        guard let oldIndex = documents.firstIndex(where: { $0.id == documentID }) else { return }
        let otherDocuments = documents.filter { $0.id != documentID }

        if store.activeDocument?.id == documentID {
            guard !otherDocuments.isEmpty else {
                store.secondaryReferenceDocumentID = nil
                closedDocumentIDs.insert(documentID)
                store.updateActiveStudySet { studySet in
                    studySet.viewMode = studySet.viewMode == .splitDocAndOutline ? .outlineOnly : .mindMapOnly
                }
                return
            }
            let replacement = otherDocuments[min(oldIndex, otherDocuments.count - 1)]
            readerSelectPrimaryDocument(replacement, in: store)
            guard store.activeDocument?.id == replacement.id else { return }
        }
        // Selecting the reference tab can swap the closing primary into its old pane.
        if store.secondaryReferenceDocumentID == documentID {
            store.secondaryReferenceDocumentID = nil
        }
        closedDocumentIDs.insert(documentID)
    }

    private func moveDocument(_ documentID: String, by offset: Int) {
        guard var documentIDs = readerCurrentStudySet(in: store)?.documentIDs,
              let index = documentIDs.firstIndex(of: documentID) else { return }
        let destination = index + offset
        guard documentIDs.indices.contains(destination) else { return }
        documentIDs.swapAt(index, destination)
        let documents = store.mountedDocuments
        let reordered = documentIDs
        store.updateActiveStudySet { $0.documentIDs = reordered }
        store.mountedDocuments = reordered.compactMap { id in
            documents.first(where: { $0.id == id && !$0.isTrashed })
        }
    }
}

// MARK: - Top-Rounded Seamless Raised Document Tab Shapes (Open-Bottom Stroke Fuses into Reader)

private struct ReaderTopRoundedTabShape: Shape {
    var radius: CGFloat = 6.0

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(radius, min(rect.width * 0.5, rect.height))
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Open-bottom stroke path (left, top, right only — zero bottom closure so active tab fuses cleanly with reader pane!)
private struct ReaderOpenBottomTabStrokeShape: Shape {
    var radius: CGFloat = 6.0

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(radius, min(rect.width * 0.5, rect.height))
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return p
    }
}

// MARK: - Continuous Document Tab Item (Shared Subbar Height, 9pt Close Artwork)

private struct ReaderDocumentTabItemView: View {
    @ObservedObject var store: AexusWorkspaceStore
    let document: AexusDocument
    let isActive: Bool
    let isSecondaryRef: Bool
    let canDetachFromSet: Bool
    let palette: AexusThemePalette
    let tabWidth: CGFloat
    let onClose: () -> Void

    @State private var isHovered = false
    @State private var isCloseHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                readerSelectPrimaryDocument(document, in: store)
            } label: {
                tabContentRow
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(document.title)
            .accessibilityValue(isActive ? "当前文档" : (isSecondaryRef ? "对照文档" : ""))
            closeTabButton
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(width: tabWidth, alignment: .leading)
        .frame(height: DocumentTabStripView.stripHeight - 1)
        .background(tabBackgroundView)
        .overlay(tabBorderOverlay)
        .onHover { isHovered = $0 }
        .workspacePointingHand()
        .contextMenu { tabContextMenuItems }
        .help(document.title)
    }

    private var tabContentRow: some View {
        HStack(spacing: 6) {
            Group {
                if palette.isDark {
                    ZStack {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(palette.cardElevatedBackground.color)
                        VStack(alignment: .leading, spacing: 2) {
                            RoundedRectangle(cornerRadius: 0.75)
                                .fill(palette.secondaryText.withOpacity(0.68).color)
                                .frame(width: 7, height: 1.4)
                            RoundedRectangle(cornerRadius: 0.75)
                                .fill(palette.secondaryText.withOpacity(0.45).color)
                                .frame(width: 8.5, height: 1.2)
                            RoundedRectangle(cornerRadius: 0.75)
                                .fill(palette.secondaryText.withOpacity(0.45).color)
                                .frame(width: 6, height: 1.2)
                        }
                    }
                } else {
                    LibraryDocumentCoverView(
                        document: document,
                        palette: palette,
                        cornerRadius: 1,
                        mediaDirectoryURL: store.database.mediaDirectoryURL
                    )
                    .overlay(
                        store.theme == .softGray
                            ? palette.subtleSurface.withOpacity(0.32).color
                            : Color.clear
                    )
                }
            }
            .frame(width: 13, height: 18)
            .background(palette.subtleSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(
                        palette.cardBorder.color.opacity(palette.isDark ? 0.9 : 0.75),
                        lineWidth: AexusTokens.Stroke.hairline
                    )
            }
            .accessibilityHidden(true)

            Text(document.title)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? palette.primaryText.color : palette.secondaryText.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isSecondaryRef {
                ReaderToolbarVectorIcon(.biDocComparison, size: 12, lineWidth: 1.50)
                    .foregroundStyle(palette.accent.color)
                    .accessibilityLabel("对照文档")
            }
        }
        .frame(height: DocumentTabStripView.stripHeight - 1)
    }

    /// The original QMB close glyph occupies 9pt; its hit region is larger than its artwork.
    private var closeTabButton: some View {
        let closeIsInteractive = isActive || isHovered || isCloseHovered
        let closeOpacity: Double = (isHovered || isCloseHovered) ? 1.0 : (isActive ? 0.72 : 0.0)
        return Button(action: onClose) {
            ReaderIcon(.closeCross, size: 14, lineWidth: 1.50)
                .foregroundStyle(isCloseHovered ? palette.primaryText.color : palette.secondaryText.color)
                .frame(width: 18, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(isCloseHovered ? palette.hoverFill.color : .clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { isCloseHovered = $0 }
        .opacity(closeOpacity)
        .allowsHitTesting(closeIsInteractive)
        .disabled(!closeIsInteractive)
        .accessibilityHidden(!closeIsInteractive)
        .accessibilityLabel("关闭文档标签页")
        .help("关闭标签页，保留学习集中的文档")
    }

    @ViewBuilder
    private var tabBackgroundView: some View {
        if isActive {
            ReaderTopRoundedTabShape(radius: 6.0)
                .fill(palette.cardBackground.color)
        } else if isHovered {
            ReaderTopRoundedTabShape(radius: 6.0)
                .fill(palette.hoverFill.color)
        }
    }

    @ViewBuilder
    private var tabBorderOverlay: some View {
        if isActive {
            ReaderOpenBottomTabStrokeShape(radius: 6.0)
                .stroke(palette.divider.color, lineWidth: AexusTokens.Stroke.hairline)
        }
    }

    @ViewBuilder
    private var tabContextMenuItems: some View {
        Button("切换为主阅读文档") {
            readerSelectPrimaryDocument(document, in: store)
        }
        Button("关闭标签页") {
            onClose()
        }
        if store.activeDocument?.id != document.id {
            if isSecondaryRef {
                Button("关闭双文对照视图") {
                    guard store.secondaryReferenceDocumentID == document.id else { return }
                    store.secondaryReferenceDocumentID = nil
                }
            } else {
                Button("设为双文对照文档 (⌥⌘S)") {
                    readerSelectReferenceDocument(id: document.id, in: store)
                }
            }
        }
        Button(document.smartCropEnabled ? "关闭智能切白边" : "开启智能切白边") {
            toggleDocumentSmartCrop(document, in: store)
        }
        .disabled(document.format != .pdf)
        Button("在 Finder 中显示原文件") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: document.filePath)])
        }
        if canDetachFromSet {
            Divider()
            Button("移出当前学习集（保留主库文档）", role: .destructive) {
                detachThisDocument()
            }
        }
    }

    private func detachThisDocument() {
        guard var ss = readerCurrentStudySet(in: store),
              ss.documentIDs.contains(document.id) else { return }
        if store.secondaryReferenceDocumentID == document.id {
            store.secondaryReferenceDocumentID = nil
        }
        ss.documentIDs.removeAll { $0 == document.id }
        if ss.activeDocumentID == document.id {
            ss.activeDocumentID = ss.documentIDs.first
        }
        let updatedIDs = ss.documentIDs
        let updatedActive = ss.activeDocumentID
        store.updateActiveStudySet {
            $0.documentIDs = updatedIDs
            $0.activeDocumentID = updatedActive
            if updatedIDs.isEmpty, $0.viewMode == .docOnly {
                $0.viewMode = .splitDocAndMindMap
            }
        }
        if let refreshed = readerCurrentStudySet(in: store) {
            store.reloadActiveStudySetContents(for: refreshed)
        }
        if let activeDocument = store.activeDocument {
            readerSelectPrimaryDocument(activeDocument, in: store)
        }
    }
}

// MARK: - Drag-Reorder Delegate for Mounted StudySet Documents

private enum DocumentTabDragPayload {
    static let contentType = UTType(exportedAs: "com.aexus.reader.document-tab")

    static func provider(for documentID: String) -> NSItemProvider {
        let provider = NSItemProvider()
        let payload = Data(documentID.utf8)
        provider.registerDataRepresentation(
            forTypeIdentifier: contentType.identifier,
            visibility: .ownProcess
        ) { completion in
            completion(payload, nil)
            return nil
        }
        return provider
    }
}

private struct DocumentTabDropReorderDelegate: DropDelegate {
    let targetDocID: String
    @Binding var draggedDocID: String?
    let store: AexusWorkspaceStore

    private func isPDFPageDrop(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [VirtualPDFSelection.dragType.identifier])
            && store.mountedDocuments.contains { $0.id == targetDocID && $0.format == .pdf && !$0.isTrashed }
            && readerCurrentStudySet(in: store)?.documentIDs.contains(targetDocID) == true
    }

    func validateDrop(info: DropInfo) -> Bool {
        if isPDFPageDrop(info) { return true }
        guard info.hasItemsConforming(to: [DocumentTabDragPayload.contentType.identifier]),
              let fromID = draggedDocID,
              let studySet = readerCurrentStudySet(in: store) else { return false }
        return studySet.documentIDs.contains(fromID) && studySet.documentIDs.contains(targetDocID)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { draggedDocID = nil }
        if isPDFPageDrop(info) {
            return store.acceptVirtualPDFDrop(info.itemProviders(for: [VirtualPDFSelection.dragType.identifier]), mode: .append(targetDocID))
        }
        guard validateDrop(info: info), let fromID = draggedDocID else { return false }
        guard fromID != targetDocID else { return true }
        guard let studySetID = readerCurrentStudySet(in: store)?.id,
              let provider = info.itemProviders(for: [DocumentTabDragPayload.contentType.identifier]).first else {
            return false
        }
        let workspace = store
        let targetID = targetDocID
        provider.loadDataRepresentation(forTypeIdentifier: DocumentTabDragPayload.contentType.identifier) { data, _ in
            // A cancelled drag may leave local presentation state behind. Match
            // the actual payload before accepting a later drag from another view.
            guard let data, String(data: data, encoding: .utf8) == fromID else { return }
            Task { @MainActor in
                guard workspace.activeRoute == .studySet(studySetID: studySetID),
                      workspace.activeStudySet?.id == studySetID,
                      var ids = workspace.activeStudySet?.documentIDs,
                      let fromIdx = ids.firstIndex(of: fromID),
                      let toIdx = ids.firstIndex(of: targetID) else { return }

                // Commit once on drop. Hovering or cancelling a drag must not
                // write the study set or invalidate the entire workspace.
                ids.move(fromOffsets: IndexSet(integer: fromIdx), toOffset: toIdx > fromIdx ? toIdx + 1 : toIdx)
                let reordered = ids
                let mountedDocuments = workspace.mountedDocuments
                workspace.updateActiveStudySet { $0.documentIDs = reordered }
                workspace.mountedDocuments = reordered.compactMap { id in
                    mountedDocuments.first(where: { $0.id == id && !$0.isTrashed })
                }
            }
        }
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return nil }
        return DropProposal(operation: .move)
    }
}

// MARK: - Attach / Import StudySet Document Popover

@MainActor
struct AttachStudyDocumentPopover: View {
    @ObservedObject var store: AexusWorkspaceStore
    @Binding var isPresented: Bool
    @State private var filterText: String = ""
    @State private var targetStudySetID: String?

    init(store: AexusWorkspaceStore, isPresented: Binding<Bool>) {
        self.store = store
        self._isPresented = isPresented
        self._targetStudySetID = State(initialValue: readerCurrentStudySet(in: store)?.id)
    }

    private var targetStudySet: StudySet? {
        guard let studySet = readerCurrentStudySet(in: store),
              studySet.id == targetStudySetID else { return nil }
        return studySet
    }

    private var unmountedDocs: [AexusDocument] {
        guard let studySet = targetStudySet else { return [] }
        let mountedSet = Set(studySet.documentIDs)
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.documents.filter { doc in
            !doc.isTrashed && !mountedSet.contains(doc.id) && (q.isEmpty || doc.title.lowercased().contains(q))
        }
    }

    var body: some View {
        let palette = store.palette

        VStack(alignment: .leading, spacing: AexusTokens.Spacing.md) {
            HStack {
                Text("管理学习集关联的文档")
                    .font(AexusTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Button {
                    guard let studySet = targetStudySet else {
                        isPresented = false
                        return
                    }
                    isPresented = false
                    LibraryImportExportCoordinator.presentImportPanel(
                        store: store,
                        intoFolderID: studySet.folderID,
                        attachToStudySetID: studySet.id
                    )
                } label: {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        ReaderIcon(.plus, size: 13.5, lineWidth: 1.50)
                        Text("从磁盘导入…")
                            .font(AexusTokens.Typography.subbarTitle)
                    }
                    .foregroundStyle(palette.accent.color)
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
            }

            HStack(spacing: AexusTokens.Spacing.xs) {
                ReaderIcon(.search, size: 13.5, lineWidth: 1.48)
                    .foregroundStyle(palette.mutedText.color)
                TextField("筛选主库已有文档…", text: $filterText)
                    .textFieldStyle(.plain)
                    .font(AexusTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
            }
            .padding(.horizontal, AexusTokens.Spacing.sm)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .fill(palette.cardElevatedBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .strokeBorder(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.subtle)
            )

            if unmountedDocs.isEmpty {
                VStack(spacing: AexusTokens.Spacing.xs) {
                    ReaderIcon(.libraryDocuments, size: 22, lineWidth: 1.52)
                        .foregroundStyle(palette.mutedText.color)
                    Text(filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "主库暂无其他未关联文档" : "没有匹配的未关联文档")
                        .font(AexusTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AexusTokens.Spacing.xl)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: AexusTokens.Spacing.xxs) {
                        ForEach(unmountedDocs) { doc in
                            Button {
                                guard let studySet = targetStudySet else {
                                    isPresented = false
                                    return
                                }
                                store.addDocumentToStudySet(
                                    documentID: doc.id,
                                    studySetID: studySet.id,
                                    openStudySet: false
                                )
                                guard targetStudySet?.id == studySet.id else { return }
                                readerSelectPrimaryDocument(doc, in: store)
                                guard store.activeDocument?.id == doc.id else { return }
                                readerRevealDocumentPane(in: store)
                                isPresented = false
                            } label: {
                                HStack(spacing: AexusTokens.Spacing.sm) {
                                    ReaderIcon(doc.format.tabIconKind, size: 15.5, lineWidth: 1.50)
                                        .foregroundStyle(palette.accent.color)
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(doc.title)
                                            .font(AexusTokens.Typography.toolbarItem())
                                            .foregroundStyle(palette.primaryText.color)
                                            .lineLimit(1)
                                        Text("\(doc.format.rawValue.uppercased()) · \(max(1, doc.pageCount)) \(doc.format == .epub ? "章" : "页")")
                                            .font(AexusTokens.Typography.microNumeric)
                                            .foregroundStyle(palette.mutedText.color)
                                    }
                                    Spacer()
                                    ReaderIcon(.plus, size: 14, lineWidth: 1.50)
                                        .foregroundStyle(palette.accent.color)
                                }
                                .padding(.horizontal, AexusTokens.Spacing.sm)
                                .padding(.vertical, AexusTokens.Spacing.xs)
                                .background(
                                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                        .fill(palette.cardElevatedBackground.color.opacity(0.65))
                                )
                            }
                            .buttonStyle(.plain)
                            .workspacePointingHand()
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
        .padding(AexusTokens.Spacing.lg)
        .frame(width: AexusTokens.cardInspectorWidth)
        .readerPopoverChrome(palette: palette)
        .onChange(of: store.activeRoute) { _, _ in
            if targetStudySet == nil { isPresented = false }
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            if targetStudySet == nil { isPresented = false }
        }
        .onExitCommand { isPresented = false }
    }
}
