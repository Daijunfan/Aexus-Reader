import SwiftUI
import AppKit
import MindMapCore
import MindMapCodec

struct GalleryRecentPreviewRequest: Equatable {
    let id = UUID()
    let url: URL
    var documentID: String { "recent:" + url.standardizedFileURL.path }
}

/// A file version is the cache identity; document UUIDs alone do not change
/// when another window or process saves new content into the same file.
private struct GalleryRecentDocumentIdentity: Hashable, Sendable {
    let path: String
    let modifiedAt: Date?
    let byteCount: UInt64

    var renderKey: String {
        let stamp = modifiedAt.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "missing"
        return "\(path.utf8.count):\(path)|\(stamp)|\(byteCount)"
    }
}

private struct GalleryRecentDocumentSnapshot: Sendable {
    let identity: GalleryRecentDocumentIdentity
    let sheet: Sheet?
    let previewError: String?
    let isMissing: Bool

    init(identity: GalleryRecentDocumentIdentity, sheet: Sheet?, previewError: String?, isMissing: Bool = false) {
        self.identity = identity
        self.sheet = sheet
        self.previewError = previewError
        self.isMissing = isMissing
    }
}

/// All recent-file reads share this actor. The synchronous decode has no
/// suspension points, so scrolling a grid never starts concurrent unzip jobs.
private actor GalleryRecentDocumentLoader {
    static let shared = GalleryRecentDocumentLoader()
    private var snapshots: [GalleryRecentDocumentIdentity: GalleryRecentDocumentSnapshot] = [:]
    private var recency: [GalleryRecentDocumentIdentity] = []
    private let capacity = 24

    func load(_ url: URL) throws -> GalleryRecentDocumentSnapshot {
        try Task.checkCancellation()
        let source = url.standardizedFileURL
        let unavailable = GalleryRecentDocumentIdentity(path: source.path, modifiedAt: nil, byteCount: 0)
        guard source.isFileURL else {
            return GalleryRecentDocumentSnapshot(identity: unavailable, sheet: nil,
                                                 previewError: "This is not a local document.")
        }

        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        } catch {
            try Task.checkCancellation()
            return GalleryRecentDocumentSnapshot(identity: unavailable, sheet: nil,
                                                 previewError: error.localizedDescription,
                                                 isMissing: missingFileError(error))
        }
        let identity = GalleryRecentDocumentIdentity(
            path: source.path,
            modifiedAt: attributes[.modificationDate] as? Date,
            byteCount: (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        )
        try Task.checkCancellation()
        if let cached = snapshots[identity] {
            recency.removeAll { $0 == identity }
            recency.append(identity)
            return cached
        }

        let snapshot: GalleryRecentDocumentSnapshot
        do {
            let workbook: Workbook?
            switch source.pathExtension.lowercased() {
            case "xmind":
                workbook = try MindMapArchive.load(source)
            case "json":
                let data = try Data(contentsOf: source, options: .mappedIfSafe)
                workbook = try JSONDecoder().decode(Workbook.self, from: data)
            default:
                workbook = nil
            }
            // Match the editor's saved-sheet selection. Imported documents may
            // use a foreign ID; native workbooks store the sheet's UUID instead.
            let sheet = workbook.flatMap { book -> Sheet? in
                guard case .string(let identifier)? = book.metadata["activeSheetId"] else {
                    return book.sheets.first
                }
                let nativeID = UUID(uuidString: identifier)
                return book.sheets.first {
                    $0.foreignID == identifier || $0.id == nativeID
                } ?? book.sheets.first
            }
            snapshot = GalleryRecentDocumentSnapshot(
                identity: identity, sheet: sheet,
                previewError: sheet == nil ? "No map preview is available for this document." : nil
            )
        } catch {
            snapshot = GalleryRecentDocumentSnapshot(identity: identity, sheet: nil,
                                                     previewError: error.localizedDescription,
                                                     isMissing: missingFileError(error))
        }
        try Task.checkCancellation()
        remember(snapshot)
        return snapshot
    }

    private func missingFileError(_ error: Error) -> Bool {
        let cocoa = error as NSError
        guard cocoa.domain == NSCocoaErrorDomain else { return false }
        return cocoa.code == CocoaError.Code.fileNoSuchFile.rawValue
            || cocoa.code == CocoaError.Code.fileReadNoSuchFile.rawValue
    }

    private func remember(_ snapshot: GalleryRecentDocumentSnapshot) {
        let identity = snapshot.identity
        // Keep only the latest observed version of each path.
        for old in recency where old.path == identity.path {
            snapshots.removeValue(forKey: old)
        }
        recency.removeAll { $0.path == identity.path }
        snapshots[identity] = snapshot
        recency.append(identity)
        while recency.count > capacity {
            snapshots.removeValue(forKey: recency.removeFirst())
        }
    }
}

/// Layout and CoreGraphics objects remain on the main actor. A second card
/// showing the same file version reuses the already-computed native scene.
@MainActor
private enum GalleryRecentDocumentRenderCache {
    private final class Box {
        let preview: GallerySheet
        init(_ preview: GallerySheet) { self.preview = preview }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 24
        return cache
    }()

    static func preview(for snapshot: GalleryRecentDocumentSnapshot) -> GallerySheet? {
        guard let sheet = snapshot.sheet else { return nil }
        let key = snapshot.identity.renderKey as NSString
        if let cached = cache.object(forKey: key) { return cached.preview }
        let preview = GallerySheet(sheet)
        cache.setObject(Box(preview), forKey: key)
        return preview
    }
}

@MainActor
private final class GalleryRecentDocumentCardModel: ObservableObject {
    struct State {
        let preview: GallerySheet?
        let modifiedAt: Date?
        let byteCount: UInt64
        let previewError: String?
        let isLoading: Bool
        let isMissing: Bool

        init(preview: GallerySheet?, modifiedAt: Date?, byteCount: UInt64 = 0, previewError: String?, isLoading: Bool, isMissing: Bool = false) {
            self.preview = preview
            self.modifiedAt = modifiedAt
            self.byteCount = byteCount
            self.previewError = previewError
            self.isLoading = isLoading
            self.isMissing = isMissing
        }
    }

    @Published private(set) var state = State(preview: nil, modifiedAt: nil,
                                             previewError: nil, isLoading: true)
    private var request = UUID()
    private var representedURL: URL?
    private var displayedIdentity: GalleryRecentDocumentIdentity?

    func load(_ url: URL) async {
        guard !Task.isCancelled else { return }
        let current = UUID()
        request = current
        if representedURL != url {
            representedURL = url
            displayedIdentity = nil
            state = State(preview: nil, modifiedAt: nil, previewError: nil, isLoading: true)
        }
        // Retain the last visible preview while a returning card checks its file.
        do {
            let snapshot = try await GalleryRecentDocumentLoader.shared.load(url)
            guard !Task.isCancelled, request == current else { return }
            if !state.isLoading, displayedIdentity == snapshot.identity,
               state.previewError == snapshot.previewError, state.isMissing == snapshot.isMissing { return }
            let preview = GalleryRecentDocumentRenderCache.preview(for: snapshot)
            guard !Task.isCancelled, request == current else { return }
            displayedIdentity = snapshot.identity
            state = State(preview: preview, modifiedAt: snapshot.identity.modifiedAt,
                          byteCount: snapshot.identity.byteCount,
                          previewError: snapshot.previewError, isLoading: false, isMissing: snapshot.isMissing)
        } catch is CancellationError {
            // A removed or reused card must not publish its previous URL's result.
        } catch {
            guard !Task.isCancelled, request == current else { return }
            state = State(preview: nil, modifiedAt: nil,
                          previewError: error.localizedDescription, isLoading: false)
        }
    }
}

/// Selection, opening and local file actions belong to the Home/document owner.
/// This view only reads a preview and sends the user's explicit action back.
@MainActor
struct GalleryRecentDocumentCard: View {
    private let url: URL
    private let selected: Bool
    private let favorite: Bool
    private let keyboardPreviewEnabled: Bool
    private let previewRequest: GalleryRecentPreviewRequest?
    private let isPreviewRequestCurrent: @MainActor (UUID) -> Bool
    private let onSelect: () -> Void
    private let onOpen: () -> Void
    private let onPreview: (URL, GallerySheet) -> Void
    private let onFavorite: () -> Void
    private let onRename: () -> Void
    private let onAction: (GalleryRecentDocumentAction) -> Void
    private let onTrash: (() -> Void)?
    @StateObject private var model = GalleryRecentDocumentCardModel()
    @State private var awaitsKeyboardPreview = false
    @State private var consumedPreviewRequest: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh

    private struct PreviewIdentity: Hashable {
        let sheetID: UUID
        let modifiedAt: Date?
    }

    private var previewIdentity: PreviewIdentity? {
        model.state.preview.map {
            PreviewIdentity(sheetID: $0.sheet.id, modifiedAt: model.state.modifiedAt)
        }
    }

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    init(url: URL, selected: Bool, favorite: Bool,
         keyboardPreviewEnabled: Bool, previewRequest: GalleryRecentPreviewRequest?,
         isPreviewRequestCurrent: @escaping @MainActor (UUID) -> Bool,
         onSelect: @escaping () -> Void, onOpen: @escaping () -> Void,
         onPreview: @escaping (URL, GallerySheet) -> Void,
         onFavorite: @escaping () -> Void, onRename: @escaping () -> Void,
         onAction: @escaping (GalleryRecentDocumentAction) -> Void,
         onTrash: (() -> Void)? = nil) {
        self.url = url
        self.selected = selected
        self.favorite = favorite
        self.keyboardPreviewEnabled = keyboardPreviewEnabled
        self.previewRequest = previewRequest
        self.isPreviewRequestCurrent = isPreviewRequestCurrent
        self.onSelect = onSelect
        self.onOpen = onOpen
        self.onPreview = onPreview
        self.onFavorite = onFavorite
        self.onRename = onRename
        self.onAction = onAction
        self.onTrash = onTrash
    }

    private var title: String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? url.lastPathComponent : name
    }

    private var directory: String {
        let parent = url.deletingLastPathComponent()
        return parent.lastPathComponent.isEmpty ? parent.path : parent.lastPathComponent
    }

    private var dateLabel: String {
        if model.state.isMissing { return zh ? "文件缺失" : "Missing file" }
        return model.state.modifiedAt?.formatted(date: .abbreviated, time: .omitted) ?? (zh ? "本地文件" : "Local file")
    }

    private var documentHelp: String {
        if model.state.isMissing { return (zh ? "文件缺失。\n" : "Missing file.\n") + url.path }
        if model.state.previewError != nil {
            return (zh ? "预览不可用，点击打开此文档。\n" : "Preview unavailable. Click to open this document.\n") + url.path
        }
        return url.path
    }

    private func openDocument() {
        onSelect()
        onOpen()
    }

    private var keyboardPreviewActive: Bool { selected && keyboardPreviewEnabled }

    private func previewFromKeyboard() {
        guard keyboardPreviewActive,
              let request = previewRequest,
              request.url.standardizedFileURL == url.standardizedFileURL,
              isPreviewRequestCurrent(request.id),
              consumedPreviewRequest != request.id else {
            awaitsKeyboardPreview = false
            return
        }
        guard let preview = model.state.preview else {
            awaitsKeyboardPreview = model.state.isLoading
            return
        }
        awaitsKeyboardPreview = false
        consumedPreviewRequest = request.id
        onPreview(url, preview)
    }

    private var accessibilitySummary: String {
        var parts = [url.deletingLastPathComponent().path]
        if favorite { parts.append("Favorite") }
        if let date = model.state.modifiedAt {
            parts.append("Modified " + date.formatted(date: .long, time: .shortened))
        }
        if model.state.isLoading { parts.append("Loading preview") }
        else if model.state.isMissing { parts.append("Missing file") }
        else if model.state.previewError != nil { parts.append("Preview unavailable") }
        return parts.joined(separator: ". ")
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            documentButton
            if model.state.preview != nil {
                previewButton.padding(MindMapTheme.Spacing.sm)
                    .transition(.opacity)
            }
        }
        .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: quietMotion),
                   value: model.state.preview != nil)
        .accessibilityElement(children: .contain)
        .task(id: url, priority: .utility) { await model.load(url) }
        .onAppear { previewFromKeyboard() }
        .onChange(of: previewRequest) { _, _ in previewFromKeyboard() }
        .onChange(of: model.state.isLoading) { _, isLoading in
            if !isLoading && awaitsKeyboardPreview { previewFromKeyboard() }
        }
        .onChange(of: keyboardPreviewActive) { _, active in
            if !active { awaitsKeyboardPreview = false }
        }
        .onDisappear { awaitsKeyboardPreview = false }
    }

    private var documentButton: some View {
        Button(action: openDocument) {
            VStack(alignment: .leading, spacing: 0) {
                thumbnail
                    .aspectRatio(1.62, contentMode: .fit)
                    .clipped()
                GalleryHairline()
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                    Text(title)
                        .font(MindMapTheme.Typography.control.weight(.medium))
                        .foregroundStyle(MindMapTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: MindMapTheme.Spacing.xxs) {
                        MindMapIcon(.folder, size: 12)
                        Text(directory)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: MindMapTheme.Spacing.xs)
                        Text(dateLabel)
                            .foregroundStyle(model.state.isMissing ? MindMapTheme.accentText : MindMapTheme.secondaryText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                }
                .padding(MindMapTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(MindMapTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.card, style: .continuous))
        }
        .buttonStyle(GalleryCardStyle(selected: selected))
        .contextMenu { localActions }
        .help(documentHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilitySummary)
        .accessibilityHint("Click to open. Press Space from the grid to preview.")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("gallery.recent." + url.path)
        .accessibilityAction(named: Text("Open")) { openDocument() }
        .accessibilityAction(named: Text(favorite ? "Remove from Favorites" : "Add to Favorites")) { onFavorite() }
        .accessibilityAction(named: Text("Duplicate")) { onAction(.duplicate(url)) }
        .accessibilityAction(named: Text("Rename")) { onRename() }
        .accessibilityAction(named: Text("Reveal in Finder")) { onAction(.reveal(url)) }
        .accessibilityAction(named: Text("Remove from Recents")) { onAction(.remove(url)) }
    }

    private var previewButton: some View {
        Button {
            if let preview = model.state.preview { onPreview(url, preview) }
        } label: {
            Label { Text(zh ? "预览" : "Preview") } icon: { MindMapIcon(.fit, size: 16) }
        }
        .buttonStyle(GalleryControlStyle(bordered: true))
        .help((zh ? "预览 " : "Preview ") + title + " · Space")
        .accessibilityLabel((zh ? "预览 " : "Preview ") + title)
        .accessibilityIdentifier("gallery.recent.preview." + url.path)
    }

    private var thumbnail: some View {
        ZStack(alignment: .topTrailing) {
            if let preview = model.state.preview {
                GalleryMap(preview: preview)
                    .id(previewIdentity)
                    .transition(.opacity)
            } else {
                ZStack {
                    MindMapTheme.canvas
                    VStack(spacing: MindMapTheme.Spacing.sm) {
                        MindMapIcon(model.state.isMissing ? .warning : .document, size: 32)
                            .foregroundStyle(model.state.isMissing ? MindMapTheme.accentText : MindMapTheme.secondaryText)
                        Text(model.state.isLoading ? (zh ? "正在加载预览…" : "Loading preview…") : model.state.isMissing ? (zh ? "文件缺失" : "Missing file") : (zh ? "本地文档" : "Local document"))
                            .font(MindMapTheme.Typography.caption)
                            .foregroundStyle(model.state.isMissing ? MindMapTheme.accentText : MindMapTheme.secondaryText)
                        if !model.state.isLoading && !model.state.isMissing {
                            Text(zh ? "预览不可用" : "Preview unavailable")
                                .font(MindMapTheme.Typography.caption)
                                .foregroundStyle(MindMapTheme.secondaryText)
                        }
                    }
                    .padding(MindMapTheme.Spacing.md)
                }
                .transition(.opacity)
            }
            if favorite {
                MindMapIcon(.star, size: 14)
                    .foregroundStyle(MindMapTheme.accentText)
                    .frame(width: 28, height: 28)
                    .background(MindMapTheme.panel.opacity(0.94), in: Circle())
                    .padding(MindMapTheme.Spacing.sm)
            }
        }
        .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: quietMotion),
                   value: previewIdentity)
        .accessibilityHidden(true)
    }

    private var localActions: some View {
        Group {
            Button(action: openDocument) {
                Label { Text(zh ? "打开" : "Open") } icon: { MindMapIcon(.folderOpen, size: 18) }
            }
            Button(action: onFavorite) {
                Label { Text(favorite ? (zh ? "取消收藏" : "Remove from Favorites") : (zh ? "加入收藏" : "Add to Favorites")) } icon: {
                    MindMapIcon(.star, size: 18)
                }
            }
            Divider()
            Button { onAction(.duplicate(url)) } label: {
                Label { Text(zh ? "创建副本" : "Duplicate") } icon: { MindMapIcon(.duplicate, size: 18) }
            }
            Button(action: onRename) {
                Label { Text(zh ? "重命名…" : "Rename…") } icon: { MindMapIcon(.edit, size: 18) }
            }
            Button { onAction(.reveal(url)) } label: {
                Label { Text(zh ? "在访达中显示" : "Reveal in Finder") } icon: { MindMapIcon(.folder, size: 18) }
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            } label: {
                Label { Text(zh ? "拷贝路径" : "Copy Path") } icon: { MindMapIcon(.copy, size: 18) }
            }
            Divider()
            Button { onAction(.remove(url)) } label: {
                Label { Text(zh ? "从最近使用中移除" : "Remove from Recents") } icon: { MindMapIcon(.close, size: 18) }
            }
            if let onTrash, !model.state.isMissing {
                Button(role: .destructive, action: onTrash) {
                    Label { Text(zh ? "移到废纸篓…" : "Move to Trash…") } icon: { MindMapIcon(.trash, size: 18) }
                }
            }
        }
    }
}

/// Compact metadata list row for Recents when List View is active.
@MainActor
struct GalleryRecentDocumentRow: View {
    private let url: URL
    private let selected: Bool
    private let favorite: Bool
    private let keyboardPreviewEnabled: Bool
    private let previewRequest: GalleryRecentPreviewRequest?
    private let isPreviewRequestCurrent: @MainActor (UUID) -> Bool
    private let onSelect: () -> Void
    private let onOpen: () -> Void
    private let onPreview: (URL, GallerySheet) -> Void
    private let onFavorite: () -> Void
    private let onRename: () -> Void
    private let onAction: (GalleryRecentDocumentAction) -> Void
    private let onTrash: (() -> Void)?
    @StateObject private var model = GalleryRecentDocumentCardModel()
    @State private var hovered = false
    @State private var awaitsKeyboardPreview = false
    @State private var consumedPreviewRequest: UUID?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    init(url: URL, selected: Bool, favorite: Bool,
         keyboardPreviewEnabled: Bool, previewRequest: GalleryRecentPreviewRequest?,
         isPreviewRequestCurrent: @escaping @MainActor (UUID) -> Bool,
         onSelect: @escaping () -> Void, onOpen: @escaping () -> Void,
         onPreview: @escaping (URL, GallerySheet) -> Void,
         onFavorite: @escaping () -> Void, onRename: @escaping () -> Void,
         onAction: @escaping (GalleryRecentDocumentAction) -> Void,
         onTrash: (() -> Void)? = nil) {
        self.url = url
        self.selected = selected
        self.favorite = favorite
        self.keyboardPreviewEnabled = keyboardPreviewEnabled
        self.previewRequest = previewRequest
        self.isPreviewRequestCurrent = isPreviewRequestCurrent
        self.onSelect = onSelect
        self.onOpen = onOpen
        self.onPreview = onPreview
        self.onFavorite = onFavorite
        self.onRename = onRename
        self.onAction = onAction
        self.onTrash = onTrash
    }

    private var title: String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? url.lastPathComponent : name
    }

    private var directory: String {
        let parent = url.deletingLastPathComponent()
        return parent.lastPathComponent.isEmpty ? parent.path : parent.lastPathComponent
    }

    private var dateLabel: String {
        if model.state.isMissing { return zh ? "文件缺失" : "Missing file" }
        return model.state.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? (zh ? "本地文件" : "Local file")
    }

    private var sizeLabel: String {
        guard !model.state.isMissing, model.state.byteCount > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(min(model.state.byteCount, UInt64(Int64.max))),
                                         countStyle: .file)
    }

    private var keyboardPreviewActive: Bool { selected && keyboardPreviewEnabled }

    private func openDocument() {
        onSelect()
        onOpen()
    }

    private func previewFromKeyboard() {
        guard keyboardPreviewActive,
              let request = previewRequest,
              request.url.standardizedFileURL == url.standardizedFileURL,
              isPreviewRequestCurrent(request.id),
              consumedPreviewRequest != request.id else {
            awaitsKeyboardPreview = false
            return
        }
        guard let preview = model.state.preview else {
            awaitsKeyboardPreview = model.state.isLoading
            return
        }
        awaitsKeyboardPreview = false
        consumedPreviewRequest = request.id
        onPreview(url, preview)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
        let hairline = MindMapTheme.hairline(for: displayScale)
        Button(action: openDocument) {
            HStack(spacing: MindMapTheme.Spacing.md) {
                ZStack {
                    if let preview = model.state.preview {
                        GalleryMap(preview: preview)
                    } else {
                        MindMapTheme.canvas
                        MindMapIcon(model.state.isMissing ? .warning : .document, size: 16)
                            .foregroundStyle(model.state.isMissing ? MindMapTheme.accentText : MindMapTheme.secondaryText)
                    }
                }
                .frame(width: 48, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(MindMapTheme.border, lineWidth: hairline)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        Text(title)
                            .font(MindMapTheme.Typography.control.weight(.medium))
                            .foregroundStyle(MindMapTheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if favorite {
                            MindMapIcon(.star, size: 12)
                                .foregroundStyle(MindMapTheme.brandAccent)
                        }
                    }
                    HStack(spacing: MindMapTheme.Spacing.xxs) {
                        MindMapIcon(.folder, size: 11)
                        Text(directory)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(sizeLabel)
                    .font(MindMapTheme.Typography.caption.monospacedDigit())
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(width: 68, alignment: .trailing)

                Text(dateLabel)
                    .font(MindMapTheme.Typography.caption.monospacedDigit())
                    .foregroundStyle(model.state.isMissing ? MindMapTheme.accentText : MindMapTheme.secondaryText)
                    .frame(width: 140, alignment: .trailing)
            }
            .padding(.horizontal, MindMapTheme.Spacing.md)
            .padding(.vertical, MindMapTheme.Spacing.xs)
            .background(selected ? MindMapTheme.selectionSurface : hovered ? MindMapTheme.hoverFill : .clear, in: shape)
            .overlay {
                shape.strokeBorder(selected ? MindMapTheme.selection : .clear, lineWidth: 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
        .contextMenu {
            Button(action: openDocument) {
                Label { Text(zh ? "打开" : "Open") } icon: { MindMapIcon(.folderOpen, size: 18) }
            }
            Button(action: onFavorite) {
                Label { Text(favorite ? (zh ? "取消收藏" : "Remove from Favorites") : (zh ? "加入收藏" : "Add to Favorites")) } icon: {
                    MindMapIcon(.star, size: 18)
                }
            }
            Divider()
            Button { onAction(.duplicate(url)) } label: {
                Label { Text(zh ? "创建副本" : "Duplicate") } icon: { MindMapIcon(.duplicate, size: 18) }
            }
            Button(action: onRename) {
                Label { Text(zh ? "重命名…" : "Rename…") } icon: { MindMapIcon(.edit, size: 18) }
            }
            Button { onAction(.reveal(url)) } label: {
                Label { Text(zh ? "在访达中显示" : "Reveal in Finder") } icon: { MindMapIcon(.folder, size: 18) }
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            } label: {
                Label { Text(zh ? "拷贝路径" : "Copy Path") } icon: { MindMapIcon(.copy, size: 18) }
            }
            Divider()
            Button { onAction(.remove(url)) } label: {
                Label { Text(zh ? "从最近使用中移除" : "Remove from Recents") } icon: { MindMapIcon(.close, size: 18) }
            }
            if let onTrash, !model.state.isMissing {
                Button(role: .destructive, action: onTrash) {
                    Label { Text(zh ? "移到废纸篓…" : "Move to Trash…") } icon: { MindMapIcon(.trash, size: 18) }
                }
            }
        }
        .help(url.path)
        .task(id: url, priority: .utility) { await model.load(url) }
        .onAppear { previewFromKeyboard() }
        .onChange(of: previewRequest) { _, _ in previewFromKeyboard() }
        .onChange(of: model.state.isLoading) { _, isLoading in
            if !isLoading && awaitsKeyboardPreview { previewFromKeyboard() }
        }
        .onChange(of: keyboardPreviewActive) { _, active in
            if !active { awaitsKeyboardPreview = false }
        }
        .onDisappear { awaitsKeyboardPreview = false }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("gallery.recent.row." + url.path)
    }
}
