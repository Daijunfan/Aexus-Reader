import AppKit
import MarginCore
import PDFKit
import UniformTypeIdentifiers

/// A transparent sibling of PDFKit's page view. Pages own paper geometry;
/// only visible note rectangles receive mouse events or editable subviews.
@MainActor
final class ReaderPDFExtendedNoteOverlay: NSView {
    private weak var store: MarginWorkspaceStore?
    private weak var pdfView: PDFView?
    private var notes: [String: PDFExtendedNote] = [:]
    private var papers: [String: ReaderPDFNotePaper] = [:]
    private var gutters: [Int: ReaderPDFNoteGutterHandle] = [:]
    private var activeID: String?
    private var requestedEdit: String?
    private var frameUpdateScheduled = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    func update(store: MarginWorkspaceStore, document: MarginDocument, notes: [PDFExtendedNote], in pdfView: PDFView) {
        self.store = store
        self.pdfView = pdfView
        self.notes = Dictionary(uniqueKeysWithValues: notes.filter { $0.documentID == document.id }.map { ($0.id, $0) })
        scheduleFrameUpdate()
    }

    func scheduleFrameUpdate() {
        guard !frameUpdateScheduled, !notes.isEmpty || !papers.isEmpty || !gutters.isEmpty || store?.pdfExtendedDefaultMode == .margin else { return }
        frameUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.frameUpdateScheduled = false
            self.updateFrames()
        }
    }

    func updateFrames() {
        guard let pdfView, let store else { return }
        let placements = pdfView.readerExtendedNoteFrames()
        var visible: Set<String> = []
        for (id, frame) in placements {
            guard let note = notes[id] else { continue }
            let local = convert(frame, from: pdfView)
            guard local.intersects(visibleRect), local.width > 0, local.height > 0 else { continue }
            visible.insert(id)
            let paper: ReaderPDFNotePaper
            if let existing = papers[id] { paper = existing }
            else {
                paper = ReaderPDFNotePaper(note: note, store: store)
                paper.onActivate = { [weak self] in self?.activate(id) }
                paper.onFinish = { [weak self] in self?.activate(nil) }
                papers[id] = paper
                if let divider = gutters.values.first { addSubview(paper, positioned: .below, relativeTo: divider) }
                else { addSubview(paper) }
            }
            paper.isHidden = false
            if paper.frame != local { paper.frame = local }
            paper.update(note, scale: max(0.01, pdfView.scaleFactor))
            if requestedEdit == id {
                requestedEdit = nil
                activate(id)
                paper.beginDefaultEditing()
            }
        }
        for (id, paper) in papers where !visible.contains(id) {
            if id == activeID, notes[id] != nil {
                // A document reflow can temporarily remove a page from PDFKit.
                // Keep its actual text view, first responder and unsaved input.
                paper.isHidden = true
            } else {
                paper.removeFromSuperview()
                papers.removeValue(forKey: id)
                if id == activeID { activeID = nil }
            }
        }
        let edges = pdfView.readerFolds?.visibleGutters(in: pdfView) ?? []
        let visibleGutters = Set(edges.map(\.index))
        for (index, handle) in gutters where !visibleGutters.contains(index) && !handle.isResizing {
            handle.removeFromSuperview()
            gutters.removeValue(forKey: index)
        }
        for edge in edges {
            let handle = gutters[edge.index] ?? ReaderPDFNoteGutterHandle(slotIndex: edge.index)
            if handle.superview == nil {
                gutters[edge.index] = handle
                handle.commit = { [weak store] width in store?.pdfExtendedMarginWidth = width }
                handle.syncGeometry = { [weak self, weak pdfView, weak handle] in
                    guard let self, let pdfView, let handle,
                          let current = pdfView.readerFolds?.visibleGutters(in: pdfView).first(where: { $0.index == handle.slotIndex }) else { return }
                    handle.setGeometry(frame: self.convert(current.edge, from: pdfView), width: current.width, scale: current.scale)
                }
                addSubview(handle, positioned: .above, relativeTo: nil)
            }
            handle.setGeometry(frame: convert(edge.edge, from: pdfView), width: edge.width, scale: edge.scale)
        }
    }

    func edit(noteID: String) {
        requestedEdit = noteID
        scheduleFrameUpdate()
    }

    func flushVersionDraft(_ request: NotebookVersionEditFlush) {
        for paper in papers.values {
            let note = paper.note
            let owner = note.studySetID.isEmpty ? NotebookVersionOwner(kind: .document, id: note.documentID)
                                                : NotebookVersionOwner(kind: .study, id: note.studySetID)
            if owner == request.owner, !paper.flushVersionDraft() { request.decline("纸面文字尚未提交，请先完成输入。") }
        }
    }

    private func activate(_ id: String?) {
        if activeID != id {
            if let old = activeID, let paper = papers[old], !paper.endEditingPaper() { return }
            activeID = id
        }
        if let id { papers[id]?.showTools() }
    }
}

/// Direct paper input. Control sizes are in screen points, while text,
/// pen paths and manual paper height persist in the source page's points.
@MainActor
final class ReaderPDFNotePaper: NSView, NSTextViewDelegate {
    enum Tool { case text, pen, eraser }
    private(set) var note: PDFExtendedNote
    private var scale: CGFloat = 1
    private weak var store: MarginWorkspaceStore?
    private func displayed(_ note: PDFExtendedNote) -> PDFExtendedNote {
        var copy = note
        copy.mode = store?.pdfExtendedPlacement.displayMode(for: note.mode) ?? note.mode
        return copy
    }
    private var isCollapsed: Bool { displayed(note).mode == .collapsed }
    var onActivate: (() -> Void)?
    var onFinish: (() -> Void)?
    private var active = false
    private var tool: Tool = .text
    private var colorIndex = 2
    private var penWidth: Double = 2.5
    private var ink: PDFExtendedNote.Stroke?
    private var erasedIDs: Set<String> = []
    private var dragScale: CGFloat = 1
    private var lastErasePoint: CGPoint?
    private var resizing = false
    private var editingBlock: CommentBlock?
    private var input: NSTextView?
    private var scroller: NSScrollView?
    private var pendingSave: Task<Void, Never>?
    private var endingInput = false
    private lazy var toolbar = NSStackView(views: [insertButton, textButton, penButton, eraserButton, menuButton])
    private lazy var insertButton = button("plus", "添加内容", #selector(showInsert(_:)))
    private lazy var textButton = button("text.cursor", "编辑文字", #selector(selectText))
    private lazy var penButton = button("pencil.tip", "在笔记上书写", #selector(selectPen))
    private lazy var eraserButton = button("eraser", "擦除笔记笔迹", #selector(selectEraser))
    private lazy var menuButton = button("ellipsis.circle", "笔记选项", #selector(showOptions(_:)))

    init(note: PDFExtendedNote, store: MarginWorkspaceStore) {
        self.note = note
        self.store = store
        super.init(frame: .zero)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("reader.extendedNote.\(note.id)")
        setAccessibilityLabel("扩展笔记")
        toolbar.orientation = .horizontal
        toolbar.spacing = 2
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = 4
        toolbar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        toolbar.isHidden = true
        addSubview(toolbar)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var paperWidth: CGFloat { bounds.width / scale }

    func update(_ incoming: PDFExtendedNote, scale: CGFloat) {
        var needsRelayout = false
        // A background PDF composition can finish after a local save.
        if incoming.revision >= note.revision, incoming != note {
            note = incoming
            if let block = editingBlock, let newer = incoming.blocks.first(where: { $0.id == block.id }),
               input?.string == block.content, !((input?.hasMarkedText()) ?? false) {
                input?.string = newer.content
                editingBlock = newer
            }
            needsDisplay = true
            needsRelayout = true
        }
        if abs(self.scale - scale) > 0.0005 {
            self.scale = scale
            needsDisplay = true
            needsRelayout = true
        }
        let shouldHideToolbar = !active || isCollapsed
        if toolbar.isHidden != shouldHideToolbar {
            toolbar.isHidden = shouldHideToolbar
            needsRelayout = true
        }
        if needsRelayout {
            needsLayout = true
        }
    }

    private func button(_ icon: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: icon, accessibilityDescription: label) ?? NSImage(),
                              target: self, action: action)
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier("reader.extendedNote.\(icon)")
        button.widthAnchor.constraint(equalToConstant: 23).isActive = true
        return button
    }

    override func layout() {
        super.layout()
        let compact = bounds.width < 150
        for control in [insertButton, textButton, penButton, eraserButton] { control.isHidden = compact }
        let width: CGFloat = compact ? 25 : 125
        toolbar.frame = CGRect(x: max(2, bounds.width - width - 4), y: 1, width: min(width, bounds.width), height: 23)
        layoutInput()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, paperWidth > 0 else { return }
        var drawing = displayed(note)
        if !erasedIDs.isEmpty { drawing.strokes.removeAll { erasedIDs.contains($0.id) } }
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        let height = bounds.height / scale
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        PDFExtendedNoteRenderer.draw(drawing, in: CGRect(x: 0, y: 0, width: paperWidth, height: height), context: context)
        context.restoreGState()
        if let ink {
            context.saveGState()
            context.scaleBy(x: scale * dragScale, y: scale * dragScale)
            PDFExtendedNoteRenderer.draw(ink, in: context)
            context.restoreGState()
        }
        if active, !isCollapsed {
            context.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor)
            context.setLineWidth(1)
            context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
            context.move(to: CGPoint(x: bounds.maxX - 10, y: bounds.maxY - 3))
            context.addLine(to: CGPoint(x: bounds.maxX - 3, y: bounds.maxY - 10))
            context.strokePath()
        }
    }

    func showTools() {
        active = true
        toolbar.isHidden = isCollapsed
        needsLayout = true
        needsDisplay = true
        updateToolButtons()
    }

    @discardableResult func endEditingPaper() -> Bool {
        guard finishText() else { return false }
        active = false
        toolbar.isHidden = true
        needsDisplay = true
        return true
    }

    func beginDefaultEditing() {
        guard !isCollapsed else { setMode(.embedded); return }
        if let block = note.blocks.first(where: { $0.kind == .plainText || $0.kind == .markdown || $0.kind == .latex }) {
            edit(block)
        } else { addBlock(.plainText) }
    }

    private func local(_ event: NSEvent) -> CGPoint {
        let location = convert(event.locationInWindow, from: nil)
        return CGPoint(x: max(0, location.x / scale), y: max(0, location.y / scale))
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        if isCollapsed { setMode(.embedded); return }
        let pos = local(event)
        if tool == .text, pos.x >= paperWidth - 13 / scale, pos.y >= (bounds.height - 13) / scale {
            resizing = finishText()
            return
        }
        switch tool {
        case .pen:
            guard finishText() else { return }
            dragScale = PDFExtendedNoteRenderer.inkScale(of: note, width: paperWidth)
            ink = .init(points: [inkPoint(pos)], colorIndex: colorIndex, width: penWidth)
            needsDisplay = true
        case .eraser:
            dragScale = PDFExtendedNoteRenderer.inkScale(of: note, width: paperWidth)
            erase(at: pos)
        case .text:
            let frames = PDFExtendedNoteRenderer.blockFrames(of: displayed(note), width: paperWidth)
            if let block = note.blocks.first(where: { frames[$0.id]?.contains(pos) == true }) {
                edit(block)
            } else if pos.y >= PDFExtendedNoteRenderer.header {
                addBlock(.plainText)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pos = local(event)
        if resizing { return }
        if ink != nil {
            let sample = inkPoint(pos)
            if sample != ink?.points.last { ink?.points.append(sample); needsDisplay = true }
        } else if tool == .eraser { erase(at: pos) }
    }

    override func mouseUp(with event: NSEvent) {
        if resizing {
            resizing = false
            var updated = note
            updated.minimumHeight = max(36, local(event).y)
            _ = save(updated, "调整笔记高度")
        } else if var stroke = ink {
            let endpoint = inkPoint(local(event))
            if endpoint != stroke.points.last { stroke.points.append(endpoint) }
            ink = nil
            var updated = note
            updated.strokes.append(stroke)
            _ = save(updated, "手写笔记")
        } else if tool == .eraser {
            erase(at: local(event))
            var updated = note
            updated.strokes.removeAll { erasedIDs.contains($0.id) }
            erasedIDs.removeAll()
            lastErasePoint = nil
            _ = save(updated, "擦除笔记笔迹")
        }
        needsDisplay = true
    }

    private func inkPoint(_ point: CGPoint) -> CodablePoint {
        .init(x: point.x / dragScale, y: point.y / dragScale)
    }

    private func erase(at point: CGPoint) {
        let current = inkPoint(point).cgPoint
        let previous = lastErasePoint ?? current
        for stroke in note.strokes where !erasedIDs.contains(stroke.id) {
            let radius = max(4, 7 / (scale * dragScale)) + stroke.width / 2
            var a = stroke.points.first?.cgPoint ?? .zero
            for p in stroke.points {
                let b = p.cgPoint
                if Self.near(previous, current, a, b, radius: radius) {
                    erasedIDs.insert(stroke.id)
                    break
                }
                a = b
            }
        }
        lastErasePoint = current
        needsDisplay = true
    }

    private static func near(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, radius: CGFloat) -> Bool {
        func distance(_ p: CGPoint, _ start: CGPoint, _ end: CGPoint) -> CGFloat {
            let x = end.x - start.x, y = end.y - start.y
            let t = min(1, max(0, ((p.x - start.x) * x + (p.y - start.y) * y) / max(0.00001, x * x + y * y)))
            return hypot(p.x - start.x - t * x, p.y - start.y - t * y)
        }
        func cross(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        if cross(a, b, c) * cross(a, b, d) < 0 && cross(c, d, a) * cross(c, d, b) < 0 { return true }
        return min(distance(a, c, d), distance(b, c, d), distance(c, a, b), distance(d, a, b)) <= radius
    }

    @objc func selectText() {
        guard setTool(.text) else { return }
        beginDefaultEditing()
    }
    @objc func selectPen() { _ = setTool(.pen) }
    @objc func selectEraser() { _ = setTool(.eraser) }

    private func setTool(_ chosen: Tool) -> Bool {
        guard finishText() else { return false }
        tool = chosen
        updateToolButtons()
        window?.makeFirstResponder(self)
        return true
    }

    private func updateToolButtons() {
        for (button, selected) in [(textButton, tool == .text), (penButton, tool == .pen), (eraserButton, tool == .eraser)] {
            button.contentTintColor = selected ? .controlAccentColor : .secondaryLabelColor
        }
    }

    func addBlock(_ kind: CommentBlockKind) {
        guard kind == .plainText || kind == .markdown || kind == .latex else { return }
        edit(CommentBlock(kind: kind))
    }

    private func edit(_ block: CommentBlock) {
        if editingBlock?.id == block.id { window?.makeFirstResponder(input); return }
        guard finishText() else { return }
        tool = .text
        updateToolButtons()
        let editor = NSTextView()
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.font = block.kind == .latex ? .monospacedSystemFont(ofSize: 13 * scale, weight: .regular) : .systemFont(ofSize: 13 * scale)
        editor.textContainerInset = CGSize(width: 2, height: 1)
        editor.textContainer?.lineFragmentPadding = 0
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.allowsUndo = true
        editor.drawsBackground = true
        editor.backgroundColor = .textBackgroundColor
        editor.string = block.content
        editor.delegate = self
        editor.setAccessibilityLabel(block.kind == .image ? "图片说明" : block.kind.displayTitle)
        editor.setAccessibilityIdentifier("reader.extendedNote.input")
        let scroll = NSScrollView()
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .lineBorder
        addSubview(scroll)
        editingBlock = block
        input = editor
        scroller = scroll
        layoutInput()
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
    }

    private func layoutInput() {
        guard let block = editingBlock, let input, let scroller, paperWidth > 0 else { return }
        var preview = note
        var content = block
        content.content = input.string
        if let i = preview.blocks.firstIndex(where: { $0.id == block.id }) { preview.blocks[i] = content }
        else { preview.blocks.append(content) }
        let frame = PDFExtendedNoteRenderer.blockFrames(of: displayed(preview), width: paperWidth)[block.id]
            ?? CGRect(x: 14, y: PDFExtendedNoteRenderer.header, width: max(1, paperWidth - 28), height: 22)
        let available = max(22, bounds.height - 26)
        let height = min(available, max(25, (block.kind == .image ? 24 : frame.height + 7) * scale))
        let y = frame.minY * scale + (block.kind == .image ? frame.height * scale - height : 0)
        scroller.frame = CGRect(x: max(1, frame.minX * scale - 2), y: max(1, min(bounds.height - height - 2, y)),
                                width: max(2, frame.width * scale + 4), height: height)
        let size = scroller.contentSize
        input.minSize = CGSize(width: 0, height: size.height)
        input.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.frame.size.width = size.width
    }

    func textDidChange(_ notification: Notification) {
        let owner = note.studySetID.isEmpty ? NotebookVersionOwner(kind: .document, id: note.documentID)
                                            : NotebookVersionOwner(kind: .study, id: note.studySetID)
        store?.notebookVersionDraftChanged(for: owner)
        layoutInput()
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled, let self, self.input?.hasMarkedText() == false else { return }
            _ = self.commitText(ending: false)
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        guard !endingInput else { return }
        _ = finishText()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { _ = finishText(); return true }
        return false
    }

    @discardableResult func finishText() -> Bool {
        pendingSave?.cancel()
        guard !endingInput, input != nil else { return true }
        endingInput = true
        defer { endingInput = false }
        guard commitText(ending: true) else { return false }
        input?.delegate = nil
        if window?.firstResponder === input { window?.makeFirstResponder(self) }
        scroller?.removeFromSuperview()
        input = nil
        scroller = nil
        editingBlock = nil
        return true
    }

    private func commitText(ending: Bool) -> Bool {
        guard var block = editingBlock, let text = input?.string else { return true }
        var updated = note
        if let i = updated.blocks.firstIndex(where: { $0.id == block.id }) {
            if updated.blocks[i].content != block.content, text != block.content, text != updated.blocks[i].content {
                // Preserve both edits if the native CLI changed this same paragraph.
                block.id = UUID().uuidString
                block.content = text
                updated.blocks.insert(block, at: i + 1)
            } else if ending, text.isEmpty, block.kind != .image {
                updated.blocks.remove(at: i)
            } else if text != block.content {
                updated.blocks[i].content = text
                block = updated.blocks[i]
            }
        } else if !text.isEmpty {
            block.content = text
            updated.blocks.append(block)
        }
        guard save(updated, "编辑笔记内容") else { return false }
        editingBlock = block
        return true
    }

    func flushVersionDraft() -> Bool {
        guard input != nil else { return true }
        guard input?.hasMarkedText() != true else { return false }
        pendingSave?.cancel()
        return commitText(ending: false)
    }

    @discardableResult private func save(_ next: PDFExtendedNote, _ action: String) -> Bool {
        guard note != next else { return true }
        guard let store else { return false }
        do {
            note = try store.savePDFExtendedNote(next, actionName: action)
            needsDisplay = true
            needsLayout = true
            return true
        } catch {
            store.showToast(error.localizedDescription)
            return false
        }
    }

    func setMode(_ mode: PDFExtendedNote.Mode) {
        guard finishText() else { return }
        var updated = note
        updated.mode = mode
        if save(updated, "切换笔记位置") { toolbar.isHidden = !active || mode == .collapsed }
    }

    func insertImage(from url: URL) {
        guard finishText(), let store else { return }
        do {
            let path = try PDFExtendedNote.importImage(at: url, into: store.database.mediaDirectoryURL)
            var updated = note
            updated.blocks.append(CommentBlock(kind: .image, imagePath: path))
            _ = save(updated, "插入笔记图片")
        } catch { store.showToast(error.localizedDescription) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                               options: [.urlReadingFileURLsOnly: true]) as? [URL],
              let url = urls.first else { return false }
        onActivate?()
        insertImage(from: url)
        return true
    }

    @objc private func chooseImage() {
        guard NSApp?.activationPolicy() != .prohibited else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url { self?.insertImage(from: url) }
        }
    }

    func deleteNote() {
        guard finishText(), let store else { return }
        do { try store.deletePDFExtendedNote(note); onFinish?() }
        catch { store.showToast(error.localizedDescription) }
    }

    private func action(_ title: String, _ block: @escaping () -> Void) -> NSMenuItem {
        let item = NoteMenuAction(title: title)
        item.action = #selector(NoteMenuAction.performAction)
        item.target = item
        item.handler = block
        return item
    }

    private func insertMenu() -> NSMenu {
        let menu = NSMenu()
        for kind in [CommentBlockKind.plainText, .markdown, .latex] {
            menu.addItem(action("添加\(kind.displayTitle)") { [weak self] in self?.addBlock(kind) })
        }
        menu.addItem(action("插入图片…") { [weak self] in self?.chooseImage() })
        return menu
    }

    @objc private func showInsert(_ button: NSButton) {
        insertMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.height), in: button)
    }

    @objc private func showOptions(_ button: NSButton) {
        optionsMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.height), in: button)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onActivate?()
        let menu = optionsMenu()
        let point = local(event)
        let frames = PDFExtendedNoteRenderer.blockFrames(of: displayed(note), width: paperWidth)
        if let block = note.blocks.first(where: { frames[$0.id]?.contains(point) == true }) {
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(action("移除这段内容") { [weak self] in
                guard let self, self.finishText() else { return }
                var value = self.note
                value.blocks.removeAll { $0.id == block.id }
                _ = self.save(value, "移除笔记内容")
            }, at: 0)
            menu.insertItem(action(block.kind == .image ? "编辑图片说明" : "编辑这段内容") { [weak self] in
                self?.edit(block)
            }, at: 0)
        }
        return menu
    }

    private func optionsMenu() -> NSMenu {
        let menu = insertMenu()
        menu.addItem(.separator())
        for (title, mode) in [("嵌入正文", PDFExtendedNote.Mode.embedded), ("移至页边", .margin), ("折叠笔记", .collapsed)] {
            let item = action(title) { [weak self] in self?.setMode(mode) }
            item.state = note.mode == mode ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(action("编辑文字") { [weak self] in self?.selectText() })
        menu.addItem(action("手写") { [weak self] in self?.selectPen() })
        menu.addItem(action("橡皮擦") { [weak self] in self?.selectEraser() })
        let colors = NSMenu()
        for index in [2, 1, 3, 8, 15] {
            let swatch = MarginTokens.swatch(index)
            let item = action(swatch.name) { [weak self] in self?.colorIndex = index; self?.selectPen() }
            item.state = colorIndex == index ? .on : .off
            colors.addItem(item)
        }
        let choices = NSMenuItem(title: "笔迹颜色", action: nil, keyEquivalent: "")
        choices.submenu = colors
        menu.addItem(choices)
        let thickness = NSMenu()
        for width in [1.5, 2.5, 4.0, 6.0] {
            let item = action("\(width) pt") { [weak self] in self?.penWidth = width; self?.selectPen() }
            item.state = penWidth == width ? .on : .off
            thickness.addItem(item)
        }
        let widths = NSMenuItem(title: "笔迹粗细", action: nil, keyEquivalent: "")
        widths.submenu = thickness
        menu.addItem(widths)
        menu.addItem(.separator())
        menu.addItem(action("完成编辑") { [weak self] in self?.onFinish?() })
        menu.addItem(action("删除笔记") { [weak self] in self?.deleteNote() })
        return menu
    }
}

@MainActor
private final class NoteMenuAction: NSMenuItem {
    var handler: (() -> Void)?
    init(title: String) { super.init(title: title, action: nil, keyEquivalent: "") }
    required init(coder: NSCoder) { super.init(coder: coder) }
    @objc func performAction() { handler?() }
}
