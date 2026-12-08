import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MindMapCore
import MindMapCodec
import MindMapCanvas

// MARK: - Clipboard & Reuse Helpers

@MainActor
enum MindCodeClipboard {
    static func copyText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func copyPNGImage(
        workbook: Workbook,
        sheetID: UUID? = nil,
        branchID: UUID? = nil,
        scale: Double = 2.0,
        transparent: Bool = false
    ) throws {
        let pngData = try MindMapExport.pngData(
            for: workbook,
            sheetID: sheetID,
            branchID: branchID,
            scale: scale,
            transparent: transparent
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        if let image = NSImage(data: pngData), let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pasteboard.writeObjects([item])
    }

    static func copySVG(
        workbook: Workbook,
        sheetID: UUID? = nil,
        branchID: UUID? = nil,
        transparent: Bool = false
    ) throws {
        let svg = try MindMapExport.svgString(
            for: workbook,
            sheetID: sheetID,
            branchID: branchID,
            transparent: transparent
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(svg, forType: .string)
        if let svgData = svg.data(using: .utf8) {
            item.setData(svgData, forType: NSPasteboard.PasteboardType(UTType.svg.identifier))
        }
        pasteboard.writeObjects([item])
    }

    @discardableResult
    static func pasteFromMarkdownOrMermaid(into store: MindStore) -> Int? {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let subtrees = MindCodeDSL.parseSubtrees(trimmed), !subtrees.isEmpty else { return nil }
        let inserted = store.pasteTopics(subtrees)
        return inserted.isEmpty ? nil : inserted.count
    }
}

// MARK: - Live Code Controller (Bi-Directional Sync, Zero Infinite Loops)

@MainActor
final class LiveCodeController: ObservableObject, WorkspaceLiveCodeOwner {
    @Published var language: MindCodeLanguage
    @Published var code: String = ""
    @Published private(set) var diagnostics: [MindCodeDiagnostic] = []
    @Published private(set) var topicCount: Int = 0
    @Published private(set) var isSynced: Bool = true
    @Published private(set) var copiedCodeFlash: Bool = false

    weak var activeTextView: NSTextView?
    weak var liveCodeStore: MindStore?

    private var isApplyingFromCode = false
    private var lastAppliedStoreRevision: Int = -1
    private var lastSyncedSheetID: UUID?
    private var lastSyncedCode: String = ""
    private var hasPendingCodeEdit = false
    private var burstRecordedUndo = false
    private var lastBurstEditTime: Date?
    private let undoBurstWindow: TimeInterval = 1.2
    private var debounceTask: Task<Void, Never>?
    private var copiedFlashTask: Task<Void, Never>?

    var hasPendingLiveCodeEdit: Bool { hasPendingCodeEdit }
    var hasUncommittedLiveCodeDraft: Bool { code != lastSyncedCode }

    init(initialLanguage: MindCodeLanguage = .markdown, initialSheet: Sheet? = nil) {
        self.language = initialLanguage
        if let initialSheet {
            let serialized = MindCodeDSL.serialize(initialSheet, language: initialLanguage)
            self.code = serialized
            self.lastSyncedCode = serialized
            self.topicCount = initialSheet.allTopics.count
            self.lastSyncedSheetID = initialSheet.id
            self.isSynced = true
        }
    }

    deinit {
        debounceTask?.cancel()
        copiedFlashTask?.cancel()
    }

    func enterCodeMode(store: MindStore) {
        liveCodeStore = store
        WorkspaceInputCommit.registerLiveCodeOwner(self)
        syncFromStore(store, force: true)
    }

    func exitCodeMode() {
        WorkspaceInputCommit.unregisterLiveCodeOwner(self)
        burstRecordedUndo = false
        lastBurstEditTime = nil
    }

    func userDidEditCode(_ newCode: String, store: MindStore) {
        liveCodeStore = store
        guard activeTextView?.hasMarkedText() != true else { return }
        guard newCode != code else { return }

        let now = Date()
        if let last = lastBurstEditTime, now.timeIntervalSince(last) > undoBurstWindow {
            burstRecordedUndo = false
        }
        lastBurstEditTime = now

        code = newCode
        hasPendingCodeEdit = true
        isSynced = false
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self, weak store] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
            guard let self, let store, !Task.isCancelled else { return }
            self.applyCodeNow(store: store, recordUndo: !self.burstRecordedUndo)
        }
    }

    func flushLiveCodeForHistory(store: MindStore) {
        flushPendingSync(store: store)
    }

    @discardableResult
    func undoUncommittedLiveCodeDraftOrFlush(store: MindStore) -> Bool {
        guard activeTextView?.hasMarkedText() != true else { return false }
        let revBefore = store.revision
        if hasPendingCodeEdit {
            flushPendingSync(store: store)
        }
        // If flushing produced a real MindStore revision, let caller proceed to store.undo().
        if store.revision != revBefore {
            return false
        }
        // Otherwise, if the editor text diverged from the last synced canvas state
        // (e.g. incomplete bullet `- `, blank lines, or no-op edit), revert the draft
        // cleanly without popping an earlier committed MindStore undo step.
        if code != lastSyncedCode {
            debounceTask?.cancel()
            debounceTask = nil
            hasPendingCodeEdit = false
            burstRecordedUndo = false
            lastBurstEditTime = nil
            code = lastSyncedCode
            diagnostics = []
            topicCount = store.sheet.allTopics.count
            isSynced = true
            return true
        }
        return false
    }

    func flushPendingSync(store: MindStore) {
        // Check IME composition BEFORE cancelling debounce so an active IME
        // refusal never strands earlier pending edits.
        guard activeTextView?.hasMarkedText() != true else { return }
        debounceTask?.cancel()
        debounceTask = nil
        if hasPendingCodeEdit {
            applyCodeNow(store: store, recordUndo: !burstRecordedUndo)
        }
        burstRecordedUndo = false
        lastBurstEditTime = nil
    }

    private func endActiveCompositionIfNeeded() {
        guard let textView = activeTextView else { return }
        if textView.hasMarkedText() {
            textView.inputContext?.discardMarkedText()
            textView.unmarkText()
        }
    }

    func applyCodeNow(store: MindStore, recordUndo: Bool = true) {
        liveCodeStore = store
        guard activeTextView?.hasMarkedText() != true else { return }
        debounceTask?.cancel()
        debounceTask = nil
        hasPendingCodeEdit = false

        let result = MindCodeDSL.parse(code, language: language, baseSheet: store.sheet)
        var diags = result.diagnostics
        if result.sheets.count > 1 {
            diags.append(MindCodeDiagnostic(
                line: 1,
                message: MindMapTheme.systemPrefersChinese
                    ? "多工作表分隔符 (---) 仅在「文件 > 导入」时生效；实时代码仅编辑当前工作表。"
                    : "Multi-sheet separator (---) applies on File > Import; Live Code edits the active sheet only.",
                isError: false
            ))
        }
        diagnostics = diags

        let beforeRevision = store.revision
        isApplyingFromCode = true
        defer { isApplyingFromCode = false }

        store.applyLiveCodeSheet(
            result.sheet,
            preserveTheme: !result.hasExplicitTheme,
            preserveSkeleton: !result.hasExplicitSkeleton,
            preserveRainbow: !result.hasExplicitRainbow,
            preserveTapered: !result.hasExplicitTapered,
            preserveCompact: !result.hasExplicitCompact,
            preserveNumbering: !result.hasExplicitNumbering,
            recordUndo: recordUndo
        )
        if store.revision != beforeRevision {
            lastSyncedCode = code
            if recordUndo {
                burstRecordedUndo = true
            }
        }
        topicCount = store.sheet.allTopics.count
        lastAppliedStoreRevision = store.revision
        lastSyncedSheetID = store.sheet.id
        isSynced = true
    }

    func syncFromStore(_ store: MindStore, force: Bool = false) {
        liveCodeStore = store
        guard !isApplyingFromCode else { return }
        if !force, store.revision == lastAppliedStoreRevision, store.sheet.id == lastSyncedSheetID {
            return
        }
        // If a non-code change arrived on the same sheet while a Live Code edit is
        // still pending within its debounce window, flush the pending edit first so
        // toggling a Map/Sheet/Numbering option never wipes the user's draft.
        if !force, hasPendingCodeEdit, store.sheet.id == lastSyncedSheetID, activeTextView?.hasMarkedText() != true {
            applyCodeNow(store: store, recordUndo: !burstRecordedUndo)
        }
        debounceTask?.cancel()
        debounceTask = nil
        hasPendingCodeEdit = false
        burstRecordedUndo = false
        lastBurstEditTime = nil

        let serialized = MindCodeDSL.serialize(store.sheet, language: language)
        if code != serialized {
            code = serialized
        }
        lastSyncedCode = code
        diagnostics = []
        topicCount = store.sheet.allTopics.count
        lastAppliedStoreRevision = store.revision
        lastSyncedSheetID = store.sheet.id
        isSynced = true
    }

    func switchLanguage(_ newLanguage: MindCodeLanguage, store: MindStore) {
        guard newLanguage != language else { return }
        guard activeTextView?.hasMarkedText() != true else {
            NSSound.beep()
            return
        }
        flushPendingSync(store: store)
        language = newLanguage
        syncFromStore(store, force: true)
    }

    func loadExample(_ example: MindCodeExample, store: MindStore) {
        endActiveCompositionIfNeeded()
        debounceTask?.cancel()
        debounceTask = nil
        burstRecordedUndo = false
        lastBurstEditTime = nil
        code = language == .markdown ? example.markdown : example.mermaid
        hasPendingCodeEdit = true
        applyCodeNow(store: store, recordUndo: true)
        burstRecordedUndo = false
        lastBurstEditTime = nil
    }

    func flashCopiedCode() {
        copiedFlashTask?.cancel()
        copiedCodeFlash = true
        copiedFlashTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1600))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.copiedCodeFlash = false
        }
    }

    func openCodeFile(
        store: MindStore,
        localizedChinese: Bool = false,
        onToast: (String) -> Void,
        onError: (String) -> Void
    ) {
        guard NSApp?.activationPolicy() != .prohibited else {
            onError(localizedChinese ? "打开文件需要交互式窗口。" : "Open requires an interactive window.")
            return
        }
        endActiveCompositionIfNeeded()
        let panel = NSOpenPanel()
        let md = UTType(filenameExtension: "md") ?? .plainText
        let markdown = UTType(filenameExtension: "markdown") ?? .plainText
        let mmd = UTType(filenameExtension: "mmd") ?? .plainText
        let mermaid = UTType(filenameExtension: "mermaid") ?? .plainText
        panel.allowedContentTypes = [md, markdown, mmd, mermaid, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = localizedChinese ? "打开 Markdown 或 Mermaid 文件" : "Open Markdown or Mermaid File"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let ext = url.pathExtension.lowercased()
            let detected: MindCodeLanguage
            if ext == "mmd" || ext == "mermaid" {
                detected = .mermaid
            } else {
                detected = MindCodeDSL.detectLanguage(text)
            }
            endActiveCompositionIfNeeded()
            debounceTask?.cancel()
            debounceTask = nil
            burstRecordedUndo = false
            lastBurstEditTime = nil
            language = detected
            code = text
            hasPendingCodeEdit = true
            applyCodeNow(store: store, recordUndo: true)
            burstRecordedUndo = false
            lastBurstEditTime = nil
            onToast(localizedChinese ? "已加载 \(url.lastPathComponent)" : "Loaded \(url.lastPathComponent)")
        } catch {
            onError(error.localizedDescription)
        }
    }

    func saveCodeFile(
        store: MindStore,
        localizedChinese: Bool = false,
        onToast: (String) -> Void,
        onError: (String) -> Void
    ) {
        guard NSApp?.activationPolicy() != .prohibited else {
            onError(localizedChinese ? "保存代码需要交互式窗口。" : "Save Code requires an interactive window.")
            return
        }
        flushPendingSync(store: store)
        let panel = NSSavePanel()
        let ext = language.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
        let baseName = store.fileURL?.deletingPathExtension().lastPathComponent
            ?? (store.sheet.title.isEmpty ? (localizedChinese ? "未命名" : "Untitled") : store.sheet.title)
        panel.nameFieldStringValue = "\(baseName).\(ext)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try code.write(to: url, atomically: true, encoding: .utf8)
            onToast(localizedChinese ? "已保存 \(url.lastPathComponent)" : "Saved \(url.lastPathComponent)")
        } catch {
            onError(error.localizedDescription)
        }
    }
}

// MARK: - Syntax Highlighting Engine

@MainActor
enum MindCodeSyntaxHighlighter {
    struct Palette {
        let text: NSColor
        let muted: NSColor
        let frontmatterFence: NSColor
        let frontmatterKey: NSColor
        let frontmatterValue: NSColor
        let headingHash: NSColor
        let headingH1: NSColor
        let headingSub: NSColor
        let bullet: NSColor
        let checkboxDone: NSColor
        let checkboxOpen: NSColor
        let link: NSColor
        let quote: NSColor
        let callout: NSColor
        let math: NSColor
        let metadata: NSColor
        let priority: NSColor
        let dueDate: NSColor
        let assignee: NSColor
        let mermaidKeyword: NSColor
        let mermaidComment: NSColor
        let mermaidBracket: NSColor
        let mermaidIcon: NSColor
        let editorBackground: NSColor
        let gutterBackground: NSColor
        let gutterDivider: NSColor
        let gutterNumber: NSColor
        let gutterActiveNumber: NSColor

        static func resolve(isDark: Bool, surface: MindMapSurfacePalette? = nil) -> Palette {
            func rgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
                NSColor(
                    srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                    green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                    blue: CGFloat(hex & 0xFF) / 255.0,
                    alpha: alpha
                )
            }
            func rgba(_ c: CanvasColorRGBA, forceOpaque: Bool = false) -> NSColor {
                NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: forceOpaque ? 1.0 : c.a)
            }
            let effectiveDark = surface?.isDark ?? isDark
            if effectiveDark {
                return Palette(
                    text: rgb(0xE6E9EF),
                    muted: rgb(0x8B94A6),
                    frontmatterFence: rgb(0x838B9C),
                    frontmatterKey: rgb(0x56B6C2),
                    frontmatterValue: rgb(0x98A8FF),
                    headingHash: rgb(0xFF6B5B),
                    headingH1: rgb(0xFF7B6B),
                    headingSub: rgb(0x5CA4FF),
                    bullet: rgb(0x6C9BF2),
                    checkboxDone: rgb(0x34D399),
                    checkboxOpen: rgb(0x8B94A6),
                    link: rgb(0x5CA4FF),
                    quote: rgb(0x9AA3B5),
                    callout: rgb(0xFBBF24),
                    math: rgb(0xC084FC),
                    metadata: rgb(0xA78BFA),
                    priority: rgb(0xFB7185),
                    dueDate: rgb(0xF59E0B),
                    assignee: rgb(0x2DD4BF),
                    mermaidKeyword: rgb(0x5CA4FF),
                    mermaidComment: rgb(0x7C9BA0),
                    mermaidBracket: rgb(0xFBBF24),
                    mermaidIcon: rgb(0xC084FC),
                    editorBackground: surface.map { rgba($0.panel, forceOpaque: true) } ?? rgb(0x1D1F25),
                    gutterBackground: surface.map {
                        let c = $0.chrome
                        return NSColor(
                            srgbRed: max(0, c.r * 0.86),
                            green: max(0, c.g * 0.86),
                            blue: max(0, c.b * 0.88),
                            alpha: 1.0
                        )
                    } ?? rgb(0x15171C),
                    gutterDivider: surface.map {
                        let s = $0.separator
                        return NSColor(srgbRed: min(1, s.r + 0.12), green: min(1, s.g + 0.12), blue: min(1, s.b + 0.14), alpha: max(0.75, s.a))
                    } ?? rgb(0x343944),
                    gutterNumber: rgb(0x8A93A6),
                    gutterActiveNumber: rgb(0xDCE2EE)
                )
            } else {
                return Palette(
                    text: rgb(0x1F2329),
                    muted: rgb(0x64748B),
                    frontmatterFence: rgb(0x6B7280),
                    frontmatterKey: rgb(0x0F766E),
                    frontmatterValue: rgb(0x4F46E5),
                    headingHash: rgb(0xD93829),
                    headingH1: rgb(0xC62828),
                    headingSub: rgb(0x1D4ED8),
                    bullet: rgb(0x1D4ED8),
                    checkboxDone: rgb(0x047857),
                    checkboxOpen: rgb(0x64748B),
                    link: rgb(0x1D4ED8),
                    quote: rgb(0x475569),
                    callout: rgb(0xB45309),
                    math: rgb(0x6D28D9),
                    metadata: rgb(0x6D28D9),
                    priority: rgb(0xBE123C),
                    dueDate: rgb(0xB45309),
                    assignee: rgb(0x0F766E),
                    mermaidKeyword: rgb(0x1D4ED8),
                    mermaidComment: rgb(0x4B676B),
                    mermaidBracket: rgb(0xB45309),
                    mermaidIcon: rgb(0x6D28D9),
                    editorBackground: surface.map { rgba($0.panel, forceOpaque: true) } ?? rgb(0xFFFFFF),
                    gutterBackground: surface.map { rgba($0.chrome, forceOpaque: true) } ?? rgb(0xFAFBFD),
                    gutterDivider: surface.map { rgba($0.separator) } ?? rgb(0xE5E8EE),
                    gutterNumber: rgb(0x6B7280),
                    gutterActiveNumber: rgb(0x1F2937)
                )
            }
        }
    }

    static let baseFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    static let boldFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)
    static let italicFont: NSFont = {
        NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
    }()

    static func paragraphStyle() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.45
        return style
    }

    static func highlight(
        textStorage: NSTextStorage,
        language: MindCodeLanguage,
        isDark: Bool,
        surface: MindMapSurfacePalette? = nil
    ) {
        let fullText = textStorage.string
        let nsText = fullText as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let palette = Palette.resolve(isDark: isDark, surface: surface)
        let paragraph = paragraphStyle()

        textStorage.beginEditing()
        defer { textStorage.endEditing() }

        textStorage.setAttributes([
            .font: baseFont,
            .foregroundColor: palette.text,
            .paragraphStyle: paragraph
        ], range: fullRange)

        guard fullRange.length > 0 else { return }

        var inFrontmatter = false
        var frontmatterEnded = false
        var seenNonEmptyLine = false
        var inMathBlock = false
        var offset = 0

        while offset < nsText.length {
            let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
            let rawLine = nsText.substring(with: lineRange)
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if language == .markdown {
                if !seenNonEmptyLine && trimmed.isEmpty {
                    // Allow leading blank lines before frontmatter fence
                } else if !seenNonEmptyLine && trimmed == "---" {
                    seenNonEmptyLine = true
                    inFrontmatter = true
                    textStorage.addAttribute(.foregroundColor, value: palette.frontmatterFence, range: lineRange)
                } else if inFrontmatter && !frontmatterEnded {
                    if trimmed == "---" {
                        frontmatterEnded = true
                        inFrontmatter = false
                        textStorage.addAttribute(.foregroundColor, value: palette.frontmatterFence, range: lineRange)
                    } else {
                        let colonNSRange = (rawLine as NSString).range(of: ":")
                        if colonNSRange.location != NSNotFound {
                            let keyLen = colonNSRange.location + colonNSRange.length
                            let keyRange = NSRange(location: lineRange.location, length: min(keyLen, lineRange.length))
                            let valRange = NSRange(location: lineRange.location + keyRange.length,
                                                   length: max(0, lineRange.length - keyRange.length))
                            textStorage.addAttribute(.foregroundColor, value: palette.frontmatterKey, range: keyRange)
                            textStorage.addAttribute(.font, value: boldFont, range: keyRange)
                            if valRange.length > 0 {
                                textStorage.addAttribute(.foregroundColor, value: palette.frontmatterValue, range: valRange)
                            }
                        } else {
                            textStorage.addAttribute(.foregroundColor, value: palette.frontmatterValue, range: lineRange)
                        }
                    }
                } else {
                    if !trimmed.isEmpty { seenNonEmptyLine = true }
                    if trimmed == "$$" {
                        inMathBlock.toggle()
                        textStorage.addAttribute(.foregroundColor, value: palette.math, range: lineRange)
                        textStorage.addAttribute(.font, value: boldFont, range: lineRange)
                    } else if inMathBlock {
                        textStorage.addAttribute(.foregroundColor, value: palette.math, range: lineRange)
                    } else {
                        highlightMarkdownLine(rawLine, lineRange: lineRange, in: textStorage, palette: palette)
                    }
                }
            } else {
                highlightMermaidLine(rawLine, lineRange: lineRange, in: textStorage, palette: palette)
            }

            offset = NSMaxRange(lineRange)
        }
    }

    private static func highlightMarkdownLine(
        _ line: String,
        lineRange: NSRange,
        in storage: NSTextStorage,
        palette: Palette
    ) {
        let trimmedStart = line.drop(while: { $0 == " " || $0 == "\t" })
        let indentLen = (line as NSString).length - (String(trimmedStart) as NSString).length

        // Headings: #, ##, ###... (fall through so inline tokens on headings also highlight)
        if trimmedStart.hasPrefix("#") {
            let hashes = trimmedStart.prefix(while: { $0 == "#" })
            let hashCount = hashes.count
            let afterHashes = trimmedStart.dropFirst(hashCount)
            if hashCount <= 6 && (afterHashes.isEmpty || afterHashes.first == " " || afterHashes.first == "\t" || afterHashes.first == "\n") {
                let hashRange = NSRange(location: lineRange.location + indentLen, length: hashCount)
                let titleRange = NSRange(
                    location: NSMaxRange(hashRange),
                    length: max(0, NSMaxRange(lineRange) - NSMaxRange(hashRange))
                )
                storage.addAttributes([
                    .foregroundColor: palette.headingHash,
                    .font: boldFont
                ], range: hashRange)
                if titleRange.length > 0 {
                    storage.addAttributes([
                        .foregroundColor: hashCount == 1 ? palette.headingH1 : palette.headingSub,
                        .font: boldFont
                    ], range: titleRange)
                }
            }
        } else if trimmedStart.hasPrefix(">") {
            // Blockquotes & Callouts: > [!NOTE], > **Callout:**, > note
            let isCallout = trimmedStart.contains("**Callout:**")
                || trimmedStart.contains("[!NOTE]")
                || trimmedStart.contains("[!TIP]")
                || trimmedStart.contains("[!WARNING]")
                || trimmedStart.contains("[!IMPORTANT]")
                || trimmedStart.contains("[!CAUTION]")
            if isCallout {
                storage.addAttributes([
                    .foregroundColor: palette.callout,
                    .font: boldFont
                ], range: lineRange)
            } else {
                storage.addAttributes([
                    .foregroundColor: palette.quote,
                    .font: italicFont
                ], range: lineRange)
            }
            return
        } else if trimmedStart.hasPrefix("- ") || trimmedStart.hasPrefix("* ") || trimmedStart.hasPrefix("+ ") {
            // Bullet markers: - , * , +
            let bulletRange = NSRange(location: lineRange.location + indentLen, length: 1)
            storage.addAttributes([
                .foregroundColor: palette.bullet,
                .font: boldFont
            ], range: bulletRange)
        }

        // Inline tokens via lightweight regex
        applyRegex(#"\[[xX]\]"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.checkboxDone,
            .font: boldFont
        ])
        applyRegex(#"\[ \]"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.checkboxOpen,
            .font: boldFont
        ])
        applyRegex(#"\[[^\]]+\]\([^)]+\)"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.link,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        applyRegex(#"\[P[1-9]\]"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.priority,
            .font: boldFont
        ])
        applyRegex(#"\bdue:\s*\d{4}-\d{2}-\d{2}\b"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.dueDate
        ])
        applyRegex(#"(?<!\S)@[\p{L}\p{N}_-]+"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.assignee
        ])
        applyRegex(#"(?<!\S)#[A-Za-z0-9_-]+"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.metadata
        ])
        applyRegex(#"(?<!\])(\([^()]{1,48}\))(?=\s|$)"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.metadata
        ])
        applyRegex(#"\$\$[^$]+\$\$"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.math
        ])
    }

    private static func highlightMermaidLine(
        _ line: String,
        lineRange: NSRange,
        in storage: NSTextStorage,
        palette: Palette
    ) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("%%") {
            storage.addAttributes([
                .foregroundColor: palette.mermaidComment,
                .font: italicFont
            ], range: lineRange)
            return
        }
        applyRegex(#"\b(mindmap|root)\b"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.mermaidKeyword,
            .font: boldFont
        ])
        applyRegex(#"::icon\([^)]*\)"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.mermaidIcon
        ])
        applyRegex(#"(\(\(|\)\)|\{\{|\}\}|\]\[|\)|\(|\}|\[|\])"#, in: line, lineRange: lineRange, storage: storage, attributes: [
            .foregroundColor: palette.mermaidBracket,
            .font: boldFont
        ])
    }

    private static var regexCache: [String: NSRegularExpression] = [:]

    private static func applyRegex(
        _ pattern: String,
        in line: String,
        lineRange: NSRange,
        storage: NSTextStorage,
        attributes: [NSAttributedString.Key: Any]
    ) {
        let regex: NSRegularExpression
        if let cached = regexCache[pattern] {
            regex = cached
        } else if let compiled = try? NSRegularExpression(pattern: pattern) {
            regexCache[pattern] = compiled
            regex = compiled
        } else {
            return
        }
        let localLength = (line as NSString).length
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: localLength))
        for match in matches {
            let target = NSRange(location: lineRange.location + match.range.location, length: match.range.length)
            if NSMaxRange(target) <= storage.length {
                storage.addAttributes(attributes, range: target)
            }
        }
    }
}

// MARK: - Native Sibling Line Number Gutter (Replaces Legacy NSRulerView)

@MainActor
private final class MindCodeLineNumberGutterView: NSView {
    weak var scrollView: NSScrollView?
    weak var textView: NSTextView?
    var surface: MindMapSurfacePalette?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    var preferredWidth: CGFloat {
        guard let text = textView?.string else { return 36 }
        let lineCount = max(1, text.reduce(into: 1) { if $1 == "\n" { $0 += 1 } })
        if lineCount >= 1000 { return 48 }
        if lineCount >= 100 { return 42 }
        return 36
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = surface?.isDark ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let palette = MindCodeSyntaxHighlighter.Palette.resolve(isDark: isDark, surface: surface)

        palette.gutterBackground.setFill()
        dirtyRect.fill()

        palette.gutterDivider.setFill()
        let dividerW: CGFloat = isDark ? 1.0 : 0.5
        NSRect(x: bounds.maxX - dividerW, y: dirtyRect.minY, width: dividerW, height: dirtyRect.height).fill()

        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        layoutManager.ensureLayout(for: textContainer)

        let visibleRect = scrollView?.contentView.bounds ?? textView.visibleRect
        let origin = textView.textContainerOrigin
        let containerVisibleRect = NSRect(
            x: 0,
            y: max(0, visibleRect.origin.y - origin.y),
            width: max(1, textContainer.containerSize.width),
            height: max(1, visibleRect.height + origin.y * 2)
        )
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: containerVisibleRect, in: textContainer)
        let nsText = textView.string as NSString

        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let activeNumberFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let codeFont = MindCodeSyntaxHighlighter.baseFont
        let rightAlign = NSMutableParagraphStyle()
        rightAlign.alignment = .right
        let insetY = origin.y
        let gutterW = bounds.width

        if nsText.length == 0 {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: activeNumberFont,
                .foregroundColor: palette.gutterActiveNumber,
                .paragraphStyle: rightAlign
            ]
            let labelSize = ("1" as NSString).size(withAttributes: attrs)
            let extraRect = layoutManager.extraLineFragmentRect
            let lineH = extraRect.height > 0 ? extraRect.height : ceil((codeFont.ascender - codeFont.descender + codeFont.leading) * 1.45)
            let baselineY = insetY - visibleRect.origin.y + lineH + codeFont.descender
            let yPos = baselineY - activeNumberFont.ascender
            let drawRect = NSRect(x: 2, y: yPos, width: gutterW - 10, height: labelSize.height)
            ("1" as NSString).draw(in: drawRect, withAttributes: attrs)
            return
        }

        let firstCharIndex = visibleGlyphRange.length > 0
            ? layoutManager.characterIndexForGlyph(at: visibleGlyphRange.location)
            : 0
        let firstLineStart = nsText.lineRange(for: NSRange(location: min(firstCharIndex, max(0, nsText.length - 1)), length: 0)).location

        var lineNumber = 1
        var scanIdx = 0
        while scanIdx < firstLineStart {
            let range = nsText.lineRange(for: NSRange(location: scanIdx, length: 0))
            let nextIdx = NSMaxRange(range)
            if nextIdx <= scanIdx { break }
            scanIdx = nextIdx
            lineNumber += 1
        }

        let selectedLocation = textView.selectedRange().location
        let caretOnTrailingEmptyLine = nsText.length > 0
            && selectedLocation == nsText.length
            && nsText.character(at: nsText.length - 1) == 0x0A
        let activeLineRange = (!caretOnTrailingEmptyLine && nsText.length > 0)
            ? nsText.lineRange(for: NSRange(location: min(selectedLocation, max(0, nsText.length - 1)), length: 0))
            : NSRange(location: NSNotFound, length: 0)

        var glyphIndex = visibleGlyphRange.location
        let maxVisibleGlyph = NSMaxRange(visibleGlyphRange)
        while glyphIndex < maxVisibleGlyph {
            let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
            let lineRange = nsText.lineRange(for: NSRange(location: charIndex, length: 0))
            let lineGlyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            guard lineGlyphRange.length > 0 else { break }
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: lineGlyphRange.location, effectiveRange: nil)

            let isCurrent = !caretOnTrailingEmptyLine && lineRange.location == activeLineRange.location
            let chosenFont = isCurrent ? activeNumberFont : numberFont
            let attrs: [NSAttributedString.Key: Any] = [
                .font: chosenFont,
                .foregroundColor: isCurrent ? palette.gutterActiveNumber : palette.gutterNumber,
                .paragraphStyle: rightAlign
            ]

            let label = "\(lineNumber)" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let glyphBaseline = layoutManager.location(forGlyphAt: lineGlyphRange.location).y
            let baselineY = lineRect.minY + insetY - visibleRect.origin.y + glyphBaseline
            let yPos = round(baselineY - chosenFont.ascender)
            let drawRect = NSRect(x: 2, y: yPos, width: gutterW - 10, height: labelSize.height)
            label.draw(in: drawRect, withAttributes: attrs)

            lineNumber += 1
            let nextGlyph = NSMaxRange(lineGlyphRange)
            if nextGlyph <= glyphIndex { break }
            glyphIndex = nextGlyph
        }

        if nsText.length > 0 && nsText.character(at: nsText.length - 1) == 0x0A {
            let extraRect = layoutManager.extraLineFragmentRect
            if extraRect.height > 0 {
                let isCurrent = caretOnTrailingEmptyLine
                let chosenFont = isCurrent ? activeNumberFont : numberFont
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: chosenFont,
                    .foregroundColor: isCurrent ? palette.gutterActiveNumber : palette.gutterNumber,
                    .paragraphStyle: rightAlign
                ]
                let label = "\(lineNumber)" as NSString
                let labelSize = label.size(withAttributes: attrs)
                let baselineY = extraRect.minY + insetY - visibleRect.origin.y + extraRect.height + codeFont.descender
                let yPos = round(baselineY - chosenFont.ascender)
                let drawRect = NSRect(x: 2, y: yPos, width: gutterW - 10, height: labelSize.height)
                label.draw(in: drawRect, withAttributes: attrs)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        let visibleOriginY = scrollView?.contentView.bounds.origin.y ?? 0
        let containerY = max(0, localPoint.y + visibleOriginY - textView.textContainerOrigin.y)
        let glyphIndex = layoutManager.glyphIndex(
            for: NSPoint(x: 0, y: containerY),
            in: textContainer,
            fractionOfDistanceThroughGlyph: nil
        )
        let nsText = textView.string as NSString
        window?.makeFirstResponder(textView)
        guard nsText.length > 0 else { return }
        let charIndex = min(layoutManager.characterIndexForGlyph(at: glyphIndex), nsText.length - 1)
        let lineRange = nsText.lineRange(for: NSRange(location: charIndex, length: 0))
        textView.setSelectedRange(lineRange)
        needsDisplay = true
    }
}

// MARK: - Native AppKit Code TextView

@MainActor
private final class MindCodeNSTextView: NSTextView {
    var onEscape: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?
    var onUnmarkText: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    override func unmarkText() {
        let wasMarked = hasMarkedText()
        super.unmarkText()
        if wasMarked && !hasMarkedText() {
            onUnmarkText?()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        // NEVER call super.cancelOperation(sender): NSTextView does not
        // implement cancelOperation: and throws NSInvalidArgumentException.
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
            return
        }
        onEscape?()
    }

    override func insertTab(_ sender: Any?) {
        if hasMarkedText() {
            super.insertTab(sender)
            return
        }
        indentSelectedLines(outdent: false)
    }

    override func insertBacktab(_ sender: Any?) {
        if hasMarkedText() {
            super.insertBacktab(sender)
            return
        }
        indentSelectedLines(outdent: true)
    }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() {
            super.insertNewline(sender)
            return
        }
        let nsText = string as NSString
        let sel = selectedRange()
        let lineRange = nsText.lineRange(for: NSRange(location: sel.location, length: 0))
        let lineBeforeCursor = nsText.substring(with: NSRange(
            location: lineRange.location,
            length: max(0, sel.location - lineRange.location)
        ))

        var lineEndWithoutNewline = NSMaxRange(lineRange)
        if lineEndWithoutNewline > lineRange.location && nsText.character(at: lineEndWithoutNewline - 1) == 0x0A {
            lineEndWithoutNewline -= 1
        }
        if lineEndWithoutNewline > lineRange.location && nsText.character(at: lineEndWithoutNewline - 1) == 0x0D {
            lineEndWithoutNewline -= 1
        }
        let trailingStart = min(NSMaxRange(sel), lineEndWithoutNewline)
        let trailingText = nsText.substring(with: NSRange(
            location: trailingStart,
            length: max(0, lineEndWithoutNewline - trailingStart)
        ))

        let indent = String(lineBeforeCursor.prefix(while: { $0 == " " || $0 == "\t" }))
        let afterIndent = String(lineBeforeCursor.dropFirst(indent.count))

        // Only clear an empty bullet line when there is no trailing text after the cursor
        let isEmptyBullet = trailingText.trimmingCharacters(in: .whitespaces).isEmpty && (
            afterIndent == "- " || afterIndent == "* " || afterIndent == "+ " ||
            afterIndent == "- [ ] " || afterIndent == "- [x] " || afterIndent == "- [X] "
        )
        if isEmptyBullet {
            let replaceRange = NSRange(location: lineRange.location, length: sel.location - lineRange.location)
            if shouldChangeText(in: replaceRange, replacementString: indent) {
                replaceCharacters(in: replaceRange, with: indent)
                didChangeText()
            }
            return
        }

        var continuation = "\n" + indent
        if afterIndent.hasPrefix("- [ ] ") || afterIndent.hasPrefix("- [x] ") || afterIndent.hasPrefix("- [X] ") {
            continuation += "- [ ] "
        } else if afterIndent.hasPrefix("- ") {
            continuation += "- "
        } else if afterIndent.hasPrefix("* ") {
            continuation += "* "
        } else if afterIndent.hasPrefix("+ ") {
            continuation += "+ "
        }

        if shouldChangeText(in: sel, replacementString: continuation) {
            replaceCharacters(in: sel, with: continuation)
            didChangeText()
        }
    }

    private func indentSelectedLines(outdent: Bool) {
        let nsText = string as NSString
        let sel = selectedRange()
        let linesRange = nsText.lineRange(for: sel)
        let selectedBlock = nsText.substring(with: linesRange)
        let lines = selectedBlock.components(separatedBy: "\n")

        var newLines: [String] = []
        var firstLineDelta = 0
        var totalDelta = 0

        for (index, line) in lines.enumerated() {
            // Preserve trailing empty element produced by trailing newline
            if index == lines.count - 1 && line.isEmpty && lines.count > 1 {
                newLines.append("")
                continue
            }
            if outdent {
                if line.hasPrefix("  ") {
                    newLines.append(String(line.dropFirst(2)))
                    if index == 0 { firstLineDelta = -2 }
                    totalDelta -= 2
                } else if line.hasPrefix(" ") || line.hasPrefix("\t") {
                    newLines.append(String(line.dropFirst(1)))
                    if index == 0 { firstLineDelta = -1 }
                    totalDelta -= 1
                } else {
                    newLines.append(line)
                }
            } else {
                newLines.append("  " + line)
                if index == 0 { firstLineDelta = 2 }
                totalDelta += 2
            }
        }

        let replacement = newLines.joined(separator: "\n")
        if shouldChangeText(in: linesRange, replacementString: replacement) {
            replaceCharacters(in: linesRange, with: replacement)
            didChangeText()
            let newLocation = max(linesRange.location, sel.location + firstLineDelta)
            let newLength = max(0, sel.length + totalDelta - firstLineDelta)
            let clampedLoc = min(newLocation, (string as NSString).length)
            let clampedLen = min(newLength, (string as NSString).length - clampedLoc)
            setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
        }
    }
}

@MainActor
private final class MindCodeScrollView: NSScrollView {
    var onLayoutSynced: (() -> Void)?

    override func layout() {
        super.layout()
        syncDocumentLayout()
    }

    func syncDocumentLayout() {
        guard let textView = documentView as? NSTextView else { return }
        let contentSize = contentView.bounds.size
        let targetWidth = max(120, contentSize.width)
        let targetHeight = max(120, contentSize.height)
        if let container = textView.textContainer, let layoutManager = textView.layoutManager {
            let containerWidth = max(80, targetWidth - textView.textContainerInset.width * 2)
            if abs(container.containerSize.width - containerWidth) > 0.5 {
                container.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
            }
            layoutManager.ensureLayout(for: container)
            let usedHeight = layoutManager.usedRect(for: container).height + textView.textContainerInset.height * 2
            let finalHeight = max(targetHeight, ceil(usedHeight))
            if abs(textView.frame.origin.x) > 0.5 || abs(textView.frame.origin.y) > 0.5
                || abs(textView.frame.width - targetWidth) > 0.5
                || abs(textView.frame.height - finalHeight) > 0.5 {
                textView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: finalHeight)
            }
        }
        onLayoutSynced?()
    }
}

@MainActor
private final class MindCodeEditorContainerView: NSView {
    let gutterView = MindCodeLineNumberGutterView()
    let scrollView = MindCodeScrollView(frame: NSRect(x: 0, y: 0, width: 484, height: 700))

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(gutterView)
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let gutterW = gutterView.preferredWidth
        let totalW = bounds.width
        let totalH = bounds.height
        gutterView.frame = NSRect(x: 0, y: 0, width: gutterW, height: totalH)
        scrollView.frame = NSRect(x: gutterW, y: 0, width: max(0, totalW - gutterW), height: totalH)
        scrollView.syncDocumentLayout()
        gutterView.needsDisplay = true
    }
}

@MainActor
private struct MindCodeTextView: NSViewRepresentable {
    @Binding var text: String
    let language: MindCodeLanguage
    let surface: MindMapSurfacePalette?
    let zh: Bool
    let onBindTextView: (NSTextView?) -> Void
    let onUserEdit: (String) -> Void
    let onEndEditing: () -> Void
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> MindCodeEditorContainerView {
        let containerView = MindCodeEditorContainerView(frame: NSRect(x: 0, y: 0, width: 520, height: 700))
        let scrollView = containerView.scrollView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        // Never attach NSRulerView: on macOS 26 Tahoe inside layer-backed
        // NSSplitView/NSHostingView, verticalRulerView breaks NSTextView rendering.
        scrollView.hasVerticalRuler = false
        scrollView.rulersVisible = false

        // Explicit TextKit 1 stack so sibling gutter line numbers and syntax
        // highlighting stay deterministic with zero TextKit 2 fallback glitches.
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(containerSize: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let textView = MindCodeNSTextView(
            frame: NSRect(x: 0, y: 0, width: 480, height: 700),
            textContainer: textContainer
        )
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 10, height: 12)

        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        // Unified Undo/Redo lives in MindStore; disabling NSTextView's private
        // undoManager prevents dual-stack conflicts and undo resurrection.
        textView.allowsUndo = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.usesFindBar = true
        textView.font = MindCodeSyntaxHighlighter.baseFont
        textView.delegate = context.coordinator
        textView.onEscape = onEscape
        textView.onAppearanceChanged = { [weak coordinator = context.coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.applyVisuals(to: textView, forceHighlight: true)
        }
        textView.onUnmarkText = { [weak coordinator = context.coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.handleCommittedTextChange(textView)
        }
        textView.setAccessibilityLabel(zh ? "实时代码编辑器" : "Live Code Editor")
        textView.setAccessibilityIdentifier("livecode.editor")

        scrollView.documentView = textView

        let gutter = containerView.gutterView
        gutter.scrollView = scrollView
        gutter.textView = textView
        gutter.surface = surface
        scrollView.onLayoutSynced = { [weak gutter] in
            gutter?.needsDisplay = true
        }

        context.coordinator.containerView = containerView
        context.coordinator.textView = textView
        context.coordinator.gutterView = gutter
        context.coordinator.scrollView = scrollView
        context.coordinator.observeScroll(scrollView, textView: textView)

        textView.string = text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        context.coordinator.lastLanguage = language
        context.coordinator.lastSurface = surface
        context.coordinator.applyVisuals(to: textView, forceHighlight: true)
        containerView.needsLayout = true
        onBindTextView(textView)

        return containerView
    }

    func updateNSView(_ containerView: MindCodeEditorContainerView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        textView.onEscape = onEscape
        onBindTextView(textView)

        let languageChanged = context.coordinator.lastLanguage != language
        context.coordinator.lastLanguage = language
        let surfaceChanged = context.coordinator.lastSurface != surface
        context.coordinator.lastSurface = surface
        containerView.gutterView.surface = surface

        if textView.string != text && !textView.hasMarkedText() {
            context.coordinator.isProgrammaticUpdate = true
            let wasEmpty = textView.string.isEmpty
            let savedSelection = textView.selectedRange()
            textView.string = text
            if wasEmpty {
                textView.setSelectedRange(NSRange(location: 0, length: 0))
            } else {
                let newLength = (text as NSString).length
                let clampedLoc = min(savedSelection.location, newLength)
                let clampedLen = min(savedSelection.length, newLength - clampedLoc)
                textView.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
            }
            context.coordinator.isProgrammaticUpdate = false
            context.coordinator.applyVisuals(to: textView, forceHighlight: true)
            containerView.needsLayout = true
            containerView.scrollView.syncDocumentLayout()
            textView.needsDisplay = true
            containerView.gutterView.needsDisplay = true
        } else if languageChanged || surfaceChanged {
            context.coordinator.applyVisuals(to: textView, forceHighlight: true)
            textView.needsDisplay = true
            containerView.gutterView.needsDisplay = true
        } else {
            context.coordinator.applyVisuals(to: textView, forceHighlight: false)
        }
    }

    static func dismantleNSView(_ nsView: MindCodeEditorContainerView, coordinator: Coordinator) {
        coordinator.stopObserving()
        coordinator.parent.onBindTextView(nil)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MindCodeTextView
        weak var containerView: MindCodeEditorContainerView?
        weak var textView: MindCodeNSTextView?
        weak var gutterView: MindCodeLineNumberGutterView?
        weak var scrollView: MindCodeScrollView?
        var lastLanguage: MindCodeLanguage = .markdown
        var lastSurface: MindMapSurfacePalette?
        var isProgrammaticUpdate = false
        private var lastAppearanceDark: Bool?
        private var boundsObserver: NSObjectProtocol?
        private var textFrameObserver: NSObjectProtocol?

        init(_ parent: MindCodeTextView) {
            self.parent = parent
        }

        func observeScroll(_ scrollView: NSScrollView, textView: NSTextView) {
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.gutterView?.needsDisplay = true
                }
            }
            textView.postsFrameChangedNotifications = true
            textFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: textView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.gutterView?.needsDisplay = true
                }
            }
        }

        func stopObserving() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            if let textFrameObserver {
                NotificationCenter.default.removeObserver(textFrameObserver)
                self.textFrameObserver = nil
            }
        }

        func applyVisuals(to textView: MindCodeNSTextView, forceHighlight: Bool) {
            let surface = parent.surface
            let isDark = surface?.isDark ?? (textView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            let appearanceChanged = lastAppearanceDark != isDark
            lastAppearanceDark = isDark

            let palette = MindCodeSyntaxHighlighter.Palette.resolve(isDark: isDark, surface: surface)
            textView.drawsBackground = true
            textView.backgroundColor = palette.editorBackground
            // Never set textView.textColor on a plain-text NSTextView: doing so overwrites
            // .foregroundColor across the entire NSTextStorage and erases syntax highlighting.
            textView.typingAttributes = [
                .font: MindCodeSyntaxHighlighter.baseFont,
                .foregroundColor: palette.text,
                .paragraphStyle: MindCodeSyntaxHighlighter.paragraphStyle()
            ]
            textView.insertionPointColor = isDark
                ? NSColor(srgbRed: 0.243, green: 0.557, blue: 0.969, alpha: 1.0)
                : NSColor(srgbRed: 0.169, green: 0.490, blue: 0.914, alpha: 1.0)
            scrollView?.backgroundColor = palette.editorBackground
            scrollView?.contentView.drawsBackground = false

            if (forceHighlight || appearanceChanged) && !textView.hasMarkedText(),
               let storage = textView.textStorage {
                MindCodeSyntaxHighlighter.highlight(
                    textStorage: storage,
                    language: parent.language,
                    isDark: isDark,
                    surface: surface
                )
                textView.needsDisplay = true
            }
            gutterView?.surface = surface
            gutterView?.needsDisplay = true
        }

        func handleCommittedTextChange(_ textView: MindCodeNSTextView) {
            guard !isProgrammaticUpdate, !textView.hasMarkedText() else { return }
            let surface = parent.surface
            if let storage = textView.textStorage {
                let isDark = surface?.isDark ?? (textView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
                MindCodeSyntaxHighlighter.highlight(
                    textStorage: storage,
                    language: parent.language,
                    isDark: isDark,
                    surface: surface
                )
            }
            containerView?.needsLayout = true
            scrollView?.syncDocumentLayout()
            gutterView?.needsDisplay = true
            parent.onUserEdit(textView.string)
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let textView else { return }
            scrollView?.syncDocumentLayout()
            gutterView?.needsDisplay = true
            // Never commit uncommitted CJK IME marked text into controller.code
            guard !textView.hasMarkedText() else { return }
            handleCommittedTextChange(textView)
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let textView, !textView.hasMarkedText() else { return }
            parent.onEndEditing()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            gutterView?.needsDisplay = true
        }
    }
}

// MARK: - Resizable Hairline Split Divider

@MainActor
struct LiveCodeSplitDivider: View {
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    @State private var hovered = false
    @State private var dragging = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh

    var body: some View {
        Rectangle()
            .fill((dragging || hovered) ? surface.selection : surface.separator)
            .frame(width: MindMapTheme.hairline(for: displayScale))
            .frame(maxHeight: .infinity)
            .overlay {
                ZStack {
                    Color.clear
                        .frame(width: 7)
                    if dragging || hovered {
                        Rectangle()
                            .fill(surface.selection)
                            .frame(width: 2)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { isHovering in
                    hovered = isHovering
                    if NSApp?.activationPolicy() != .prohibited {
                        if isHovering {
                            NSCursor.resizeLeftRight.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            dragging = true
                            onDragChanged(value.translation.width)
                        }
                        .onEnded { _ in
                            dragging = false
                            onDragEnded()
                        }
                )
            }
            .zIndex(5)
            .accessibilityLabel(zh ? "调整代码编辑器宽度" : "Resize code editor")
    }
}

// MARK: - Native AppKit Pill Menu Button (Preserves Custom Pill Chrome & Icons)

@MainActor
private struct LiveCodeMenuEntry {
    let title: String
    let isDivider: Bool
    let action: (() -> Void)?

    static func item(_ title: String, action: @escaping () -> Void) -> LiveCodeMenuEntry {
        LiveCodeMenuEntry(title: title, isDivider: false, action: action)
    }

    static var divider: LiveCodeMenuEntry {
        LiveCodeMenuEntry(title: "", isDivider: true, action: nil)
    }
}

@MainActor
private final class LiveCodeMenuTarget: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke(_ sender: Any?) { handler() }
}

private final class LiveCodeAnchorBox {
    weak var view: NSView?
}

private struct LiveCodeMenuAnchorView: NSViewRepresentable {
    let box: LiveCodeAnchorBox
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        box.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if box.view !== nsView {
            box.view = nsView
        }
    }
}

@MainActor
private struct LiveCodePillMenu<Label: View>: View {
    let entries: () -> [LiveCodeMenuEntry]
    @ViewBuilder let label: () -> Label
    @State private var anchorBox = LiveCodeAnchorBox()
    @State private var activeTargets: [LiveCodeMenuTarget] = []

    var body: some View {
        Button {
            presentMenu()
        } label: {
            label()
        }
        .buttonStyle(MindMapPressStyle())
        .background(
            LiveCodeMenuAnchorView(box: anchorBox)
                .allowsHitTesting(false)
        )
    }

    private func presentMenu() {
        guard let anchorView = anchorBox.view, NSApp?.activationPolicy() != .prohibited else { return }
        let menu = NSMenu()
        var targets: [LiveCodeMenuTarget] = []
        for entry in entries() {
            if entry.isDivider {
                menu.addItem(.separator())
            } else {
                let target = LiveCodeMenuTarget { entry.action?() }
                targets.append(target)
                let item = NSMenuItem(title: entry.title, action: #selector(LiveCodeMenuTarget.invoke(_:)), keyEquivalent: "")
                item.target = target
                menu.addItem(item)
            }
        }
        activeTargets = targets
        let origin = NSPoint(x: 0, y: anchorView.isFlipped ? anchorView.bounds.height + 4 : -4)
        menu.popUp(positioning: nil, at: origin, in: anchorView)
        activeTargets = []
    }
}

// MARK: - Live Code Pane View

@MainActor
struct LiveCodeEditorPane: View {
    @ObservedObject var store: MindStore
    @ObservedObject var controller: LiveCodeController
    let paneWidth: CGFloat
    let onCopyMarkdown: () -> Void
    let onCopyMermaid: () -> Void
    let onCopyPNG: (Bool) -> Void
    let onCopySVG: () -> Void
    let onExportQuick: (String) -> Void
    let onMoreExportOptions: () -> Void
    let onToast: (String) -> Void
    let onError: (String) -> Void
    let onEscape: () -> Void

    @State private var diagnosticsPresented = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.mindMapSurfacePalette) private var surface

    private func localizedExampleTitle(_ example: MindCodeExample) -> String {
        guard zh else { return example.title }
        switch example.id {
        case "product-roadmap": return "产品路线图"
        case "system-architecture": return "系统架构"
        case "study-notes": return "学习笔记"
        case "org-chart": return "组织架构"
        case "fishbone-analysis": return "鱼骨图分析"
        case "project-timeline": return "项目时间轴"
        default: return example.title
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .zIndex(2)
            Rectangle()
                .fill(surface.separator)
                .frame(height: MindMapTheme.hairline(for: displayScale))
            MindCodeTextView(
                text: Binding(
                    get: { controller.code },
                    set: { controller.userDidEditCode($0, store: store) }
                ),
                language: controller.language,
                surface: surface,
                zh: zh,
                onBindTextView: { controller.activeTextView = $0 },
                onUserEdit: { controller.userDidEditCode($0, store: store) },
                onEndEditing: { controller.flushPendingSync(store: store) },
                onEscape: onEscape
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .layoutPriority(1)
            Rectangle()
                .fill(surface.separator)
                .frame(height: MindMapTheme.hairline(for: displayScale))
            footerBar
                .zIndex(2)
        }
        .background(surface.panel)
        .clipped()
        .snapshotGeometry("livecode.pane")
    }

    // MARK: Header Bar (36pt)

    private var headerBar: some View {
        let compactHeader = paneWidth < 470
        let narrowHeader = paneWidth < 370
        let ultraNarrowHeader = paneWidth < 315
        return HStack(spacing: narrowHeader ? 4 : 6) {
            languageSegment(compact: compactHeader, narrow: narrowHeader)
                .fixedSize(horizontal: true, vertical: false)

            LiveCodePillMenu(entries: {
                MindCodeDSL.examples.map { example in
                    let title = localizedExampleTitle(example)
                    return .item(title) {
                        controller.loadExample(example, store: store)
                        onToast(zh ? "已加载「\(title)」" : "Loaded “\(title)”")
                    }
                }
            }) {
                HStack(spacing: 3) {
                    Text(zh ? "示例" : "Examples")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    MindMapIcon(.chevronDown, size: 9)
                }
                .foregroundStyle(surface.primaryText)
                .padding(.horizontal, ultraNarrowHeader ? 5 : (narrowHeader ? 6 : 8))
                .frame(height: 24)
                .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .help(zh ? "加载 Markdown 或 Mermaid 示例" : "Load a starter Markdown or Mermaid example")

            Button {
                controller.openCodeFile(store: store, localizedChinese: zh, onToast: onToast, onError: onError)
            } label: {
                HStack(spacing: 4) {
                    MindMapIcon(.folderOpen, size: 13)
                    if !narrowHeader {
                        Text(zh ? (compactHeader ? "打开" : "打开…") : (compactHeader ? "Open" : "Open…"))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(surface.primaryText)
                .padding(.horizontal, ultraNarrowHeader ? 5 : (narrowHeader ? 6 : 8))
                .frame(height: 24)
                .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                }
            }
            .buttonStyle(MindMapPressStyle())
            .fixedSize(horizontal: true, vertical: false)
            .help(zh ? "打开 .md 或 .mmd 文件到实时代码编辑器" : "Open a .md or .mmd file into Live Code")

            Spacer(minLength: 2)

            syncDiagnosticsPill(compact: compactHeader, narrow: narrowHeader, ultraNarrow: ultraNarrowHeader)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, ultraNarrowHeader ? 6 : (narrowHeader ? 8 : 10))
        .frame(height: 36)
        .background(surface.chrome.opacity(0.85))
    }

    private func languageSegment(compact: Bool, narrow: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(MindCodeLanguage.allCases, id: \.self) { lang in
                let active = controller.language == lang
                let label: String = {
                    if narrow {
                        return lang == .markdown ? "MD" : "MMD"
                    }
                    if compact {
                        return lang == .markdown ? "MD" : "Mermaid"
                    }
                    return lang.displayLabel
                }()
                Button {
                    controller.switchLanguage(lang, store: store)
                } label: {
                    Text(label)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? surface.primaryText : surface.secondaryText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, narrow ? 6 : 8)
                        .frame(height: 22)
                        .background(
                            active ? surface.panel : .clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 1, y: 0.5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(lang.displayLabel)
            }
        }
        .padding(2)
        .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func syncDiagnosticsPill(compact: Bool, narrow: Bool, ultraNarrow: Bool = false) -> some View {
        let syncWord = zh ? (controller.isSynced ? "已同步" : "同步中…") : (controller.isSynced ? "Synced" : "Syncing…")
        let fullStatus = zh
            ? "\(controller.topicCount) 个主题 · \(syncWord)"
            : "\(controller.topicCount) \(controller.topicCount == 1 ? "topic" : "topics") · \(syncWord)"
        if controller.diagnostics.isEmpty {
            let pillText: String = {
                if ultraNarrow { return "" }
                if zh { return syncWord }
                if narrow { return "\(controller.topicCount)" }
                if compact { return "\(controller.topicCount) \(controller.topicCount == 1 ? "topic" : "topics")" }
                return fullStatus
            }()
            HStack(spacing: pillText.isEmpty ? 0 : 5) {
                Circle()
                    .fill(Color(red: 0.133, green: 0.773, blue: 0.369))
                    .frame(width: 6.5, height: 6.5)
                if !pillText.isEmpty {
                    Text(pillText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(surface.secondaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, pillText.isEmpty ? 6 : (narrow ? 7 : 8))
            .frame(height: 22)
            .background(surface.controlFill, in: Capsule())
            .help(fullStatus)
        } else {
            let diagText = narrow
                ? "\(controller.diagnostics.count)"
                : (zh
                    ? "\(controller.diagnostics.count) 项提示"
                    : "\(controller.diagnostics.count) \(controller.diagnostics.count == 1 ? "issue" : "issues")")
            Button {
                diagnosticsPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(red: 0.961, green: 0.620, blue: 0.043))
                        .frame(width: 6.5, height: 6.5)
                    Text(diagText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.85, green: 0.47, blue: 0.02))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .padding(.horizontal, narrow ? 7 : 8)
                .frame(height: 22)
                .background(Color(red: 0.961, green: 0.620, blue: 0.043).opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(zh ? "\(controller.diagnostics.count) 项实时代码诊断提示" : "\(controller.diagnostics.count) live code \(controller.diagnostics.count == 1 ? "issue" : "issues")")
            .popover(isPresented: $diagnosticsPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(zh ? "实时代码诊断" : "Live Code Diagnostics")
                        .font(MindMapTheme.Typography.section)
                        .foregroundStyle(surface.secondaryText)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(controller.diagnostics.enumerated()), id: \.offset) { _, diag in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("L\(diag.line)")
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(diag.isError ? MindMapTheme.accent : Color(red: 0.85, green: 0.47, blue: 0.02))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(
                                            (diag.isError ? MindMapTheme.accent : Color(red: 0.961, green: 0.620, blue: 0.043)).opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        )
                                    Text(diag.message)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(surface.primaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
                .padding(12)
                .frame(width: 290)
                .background(surface.panel)
            }
        }
    }

    // MARK: Footer Bar (38pt)

    private var footerBar: some View {
        let compactFooter = paneWidth < 420
        let narrowFooter = paneWidth < 330
        let ultraNarrowFooter = paneWidth < 295
        let isDarkSurface = surface?.isDark == true
        let copyImageForeground = isDarkSurface
            ? Color(red: 0.56, green: 0.79, blue: 1.0)
            : surface.selection
        let copyImageBackground = isDarkSurface
            ? surface.selection.opacity(0.24)
            : surface.selectionSurface
        let copyImageBorder = surface.selection.opacity(isDarkSurface ? 0.50 : 0.28)
        return HStack(spacing: narrowFooter ? 4 : 6) {
            Button {
                MindCodeClipboard.copyText(controller.code)
                controller.flashCopiedCode()
                onToast(zh ? "已复制 \(controller.language.displayLabel)" : "Copied \(controller.language.displayLabel)")
            } label: {
                HStack(spacing: 4) {
                    MindMapIcon(controller.copiedCodeFlash ? .check : .copy, size: 13)
                        .foregroundStyle(controller.copiedCodeFlash ? Color(red: 0.086, green: 0.639, blue: 0.290) : surface.primaryText)
                    if !ultraNarrowFooter {
                        Text(controller.copiedCodeFlash
                             ? (zh ? "已复制" : "Copied")
                             : (zh ? (compactFooter ? "复制" : "复制代码") : (compactFooter ? "Copy" : "Copy Code")))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(surface.primaryText)
                .padding(.horizontal, ultraNarrowFooter ? 6 : (narrowFooter ? 6 : 9))
                .frame(height: 26)
                .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                }
            }
            .buttonStyle(MindMapPressStyle())
            .fixedSize(horizontal: true, vertical: false)
            .help(zh ? "复制当前 \(controller.language.displayLabel) 代码到剪贴板" : "Copy current \(controller.language.displayLabel) code to clipboard")

            Button {
                onCopyPNG(false)
            } label: {
                HStack(spacing: 4) {
                    MindMapIcon(.copyImage, size: 13)
                    Text(narrowFooter ? "PNG" : (zh ? (compactFooter ? "图片" : "复制图片") : (compactFooter ? "Image" : "Copy Image")))
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(copyImageForeground)
                .padding(.horizontal, ultraNarrowFooter ? 6 : (narrowFooter ? 6 : 9))
                .frame(height: 26)
                .background(copyImageBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(copyImageBorder, lineWidth: MindMapTheme.hairline(for: displayScale))
                }
            }
            .buttonStyle(MindMapPressStyle())
            .fixedSize(horizontal: true, vertical: false)
            .help(zh ? "复制 2× 高清 PNG 脑图图片 (⌥⇧⌘C)" : "Copy 2× Retina PNG image to clipboard (⌥⇧⌘C)")

            LiveCodePillMenu(entries: {
                [
                    .item(zh ? "复制 Markdown" : "Copy Markdown") { onCopyMarkdown() },
                    .item(zh ? "复制 Mermaid" : "Copy Mermaid") { onCopyMermaid() },
                    .divider,
                    .item(zh ? "复制 PNG 图片 (2×)" : "Copy PNG Image (2×)") { onCopyPNG(false) },
                    .item(zh ? "复制透明背景 PNG (2×)" : "Copy Transparent PNG (2×)") { onCopyPNG(true) },
                    .item(zh ? "复制 SVG" : "Copy SVG") { onCopySVG() }
                ]
            }) {
                HStack(spacing: 3) {
                    Text(narrowFooter ? (zh ? "格式" : "As") : (zh ? (compactFooter ? "更多" : "复制为") : (compactFooter ? "More" : "Copy As")))
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    MindMapIcon(.chevronDown, size: 9)
                }
                .foregroundStyle(surface.primaryText)
                .padding(.horizontal, ultraNarrowFooter ? 5 : (narrowFooter ? 6 : 8))
                .frame(height: 26)
                .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .help(zh ? "将脑图复制为 Markdown、Mermaid、PNG 或 SVG" : "Copy mind map as Markdown, Mermaid, PNG, or SVG")

            Spacer(minLength: 2)

            LiveCodePillMenu(entries: {
                [
                    .item(zh ? "保存代码 (.\(controller.language.fileExtension))…" : "Save Code (.\(controller.language.fileExtension))…") {
                        controller.saveCodeFile(store: store, localizedChinese: zh, onToast: onToast, onError: onError)
                    },
                    .divider,
                    .item(zh ? "导出 .xmind…" : "Export .xmind…") { onExportQuick("xmind") },
                    .item(zh ? "导出 PNG…" : "Export PNG…") { onExportQuick("png") },
                    .item(zh ? "导出 SVG…" : "Export SVG…") { onExportQuick("svg") },
                    .item(zh ? "导出 PDF…" : "Export PDF…") { onExportQuick("pdf") },
                    .divider,
                    .item(zh ? "更多导出选项…" : "More Export Options…") { onMoreExportOptions() }
                ]
            }) {
                HStack(spacing: 4) {
                    MindMapIcon(.export, size: 13)
                    if !ultraNarrowFooter {
                        Text(zh ? "导出" : "Export")
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    MindMapIcon(.chevronDown, size: 9)
                }
                .foregroundStyle(surface.primaryText)
                .padding(.horizontal, ultraNarrowFooter ? 6 : (narrowFooter ? 6 : 9))
                .frame(height: 26)
                .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .help(zh ? "保存代码文件或导出脑图" : "Save code or export mind map")
        }
        .padding(.horizontal, ultraNarrowFooter ? 6 : (narrowFooter ? 8 : 10))
        .frame(height: 38)
        .background(surface.chrome.opacity(0.85))
    }
}

// MARK: - Floating Confirmation Toast Pill

@MainActor
struct WorkspaceToastPill: View {
    let message: String
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh

    var body: some View {
        HStack(spacing: 6) {
            MindMapIcon(.checkCircle, size: 14)
                .foregroundStyle(Color(red: 0.133, green: 0.773, blue: 0.369))
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(surface.primaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(surface.panel.opacity(0.94), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(surface.border, lineWidth: MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .shadow(color: Color.black.opacity(0.14), radius: 10, y: 3)
        .allowsHitTesting(false)
        .accessibilityLabel(message)
    }
}
