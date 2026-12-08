import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Inline draft lifecycle, geometry and IME-safe commit boundaries.
extension MapCanvas {
    private func editorFontSize(for topic: Topic, root: Bool) -> CGFloat {
        let scaled = topicFontSize(topic.style, root: root) * camera.scale
        return max(CanvasTokens.Editor.minFontSize, min(CanvasTokens.Editor.maxFontSize, scaled))
    }

    private func editorAnchorWorldRect(for node: CanvasNode) -> CGRect {
        let hasBottomAccessories = !node.topic.labels.isEmpty || equations[node.topic.id] != nil
        let hasInlineDetails = AnnotationLayout.inlineDetailsAccessoryWidth(for: node.topic) > 0
        guard hasBottomAccessories || hasInlineDetails else { return node.frame }
        // Hug the title region above labels/equations and left of trailing inline detail icons.
        let textArea = topicTextArea(for: node)
        let padX: CGFloat = node.topic.id == rootID ? 12 : 8
        let padY: CGFloat = node.topic.id == rootID ? 6 : 4
        let minX = max(node.frame.minX, textArea.minX - padX)
        let trailingLimit = hasInlineDetails
            ? max(minX + 24, textArea.maxX + 2)
            : min(node.frame.maxX, textArea.maxX + padX)
        let minY = max(node.frame.minY, textArea.minY - padY)
        let maxY = hasBottomAccessories ? min(node.frame.maxY, textArea.maxY + padY) : node.frame.maxY
        return CGRect(x: minX, y: minY, width: max(1, trailingLimit - minX), height: max(1, maxY - minY))
    }

    private func editorSelectionAttributes(background: NSColor, foreground: NSColor) -> [NSAttributedString.Key: Any] {
        let isDarkBG: Bool = {
            guard let rgb = background.usingColorSpace(.sRGB) else { return themeDark }
            return ThemePalette.relativeLuminance(
                r: Double(rgb.redComponent),
                g: Double(rgb.greenComponent),
                b: Double(rgb.blueComponent)
            ) < 0.45
        }()
        let accent = chromeAccent.usingColorSpace(.sRGB) ?? chromeAccent
        let selectionFill: NSColor
        if isDarkBG {
            let lifted = accent.blended(withFraction: CanvasTokens.Cloze.editorSelectionOnDarkLiftFraction, of: .white) ?? accent
            selectionFill = lifted.withAlphaComponent(CanvasTokens.Cloze.editorSelectionOnDarkAlpha)
        } else {
            selectionFill = accent.withAlphaComponent(CanvasTokens.Cloze.editorSelectionOnLightAlpha)
        }
        return [
            .backgroundColor: selectionFill,
            .foregroundColor: foreground
        ]
    }

    func beginEditor(_ id: UUID, initial: String? = nil) {
        guard let node = nodes[id], window != nil else { return }
        if editingNode == id, editor != nil { return }
        guard finishEditor(commit: true, updateStore: false) else { return }
        reveal(id)

        let field = CanvasTextEditor(frame: .zero)
        let root = id == rootID
        let shape = effectiveShape(for: node.topic, depth: node.depth)
        let plain = shape.contains("underline") || shape.contains("none") || shape == "bracket"
        let branch = branchColor(node.branch)
        let baseFill = NSColor.canvasHex(node.topic.style.fill) ?? (root ? rootFill :
            node.depth == 1 ? branch.withAlphaComponent(solidMainTopics ? 1 : (themeDark ? 0.22 : 0.16)) : paper)
        let editorBG: NSColor = {
            if plain { return paper }
            guard let f = baseFill.usingColorSpace(.sRGB), let p = paper.usingColorSpace(.sRGB) else { return paper }
            let a = f.alphaComponent * CGFloat(max(0, min(1, node.topic.style.fillOpacity ?? 1)))
            return NSColor(srgbRed: f.redComponent * a + p.redComponent * (1 - a),
                           green: f.greenComponent * a + p.greenComponent * (1 - a),
                           blue: f.blueComponent * a + p.blueComponent * (1 - a), alpha: 1)
        }()
        let editorFG = resolvedTopicTextColor(for: node, fill: editorBG, plain: plain)
        let cornerRadius: CGFloat = (shape.contains("pill") || shape.contains("capsule"))
            ? max(6, min(18, node.frame.height * camera.scale * 0.4))
            : (shape.contains("rect") && !shape.contains("round") ? 2 : max(4, CanvasTokens.Editor.cornerRadius * min(1, camera.scale)))

        field.string = initial ?? node.topic.title
        field.font = topicFont(node.topic.style,
                               size: editorFontSize(for: node.topic, root: root),
                               root: root, depth: node.depth)
        field.alignment = topicAlignment(node.topic.style)
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = true
        field.backgroundColor = editorBG
        field.textColor = editorFG
        field.insertionPointColor = editorFG
        field.selectedTextAttributes = editorSelectionAttributes(background: editorBG, foreground: editorFG)
        let insetScale = min(1, max(0.5, camera.scale))
        field.textContainerInset = CGSize(
            width: CanvasTokens.Editor.horizontalInset * insetScale,
            height: CanvasTokens.Editor.verticalInset * insetScale
        )
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.lineFragmentPadding = 0
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.wantsLayer = true
        field.layer?.cornerRadius = cornerRadius
        field.layer?.borderWidth = CanvasTokens.Editor.borderWidth
        field.layer?.borderColor = chromeAccent.cgColor
        field.setAccessibilityLabel("Edit topic title")
        field.setAccessibilityIdentifier("AexusTopicTitleEditor")
        field.finish = { [weak self] action in
            guard let self else { return }
            let canContinue = self.store?.editingID == id &&
                self.store?.sheet.id == self.editingSheetID &&
                self.store?.sheet.find(id) != nil
            guard self.finishEditor(commit: action != .cancel) else { return }
            self.window?.makeFirstResponder(self)
            guard canContinue else { self.refresh(); return }
            switch action {
            case .child:
                self.store?.select(id)
                self.store?.addChild(to: id)
            case .parent:
                self.store?.select(id)
                self.store?.addParent()
            case .commit, .cancel:
                break
            }
            self.refresh()
        }
        field.lostFocus = { [weak self, weak field] in
            guard let self, let field, self.editor === field else { return }
            guard self.finishEditor(commit: true) else { return }
            self.refresh()
        }
        field.changed = { [weak self] in self?.positionEditor(animateResize: true) }
        editingNode = id
        editingSheetID = store?.sheet.id
        editingOriginalTitle = node.topic.title
        editor = field
        editorWidthFloor = 0
        field.frame = camera.screen(editorAnchorWorldRect(for: node)).insetBy(dx: -2, dy: -2)
        addSubview(field)
        positionEditor(animateResize: true)
        window?.makeFirstResponder(field)
        let count = (field.string as NSString).length
        field.setSelectedRange(initial == nil ? NSRange(location: 0, length: count) : NSRange(location: count, length: 0))
        needsDisplay = true
    }

    func beginAnnotationEditor(_ target: CanvasAnnotationEditTarget) {
        guard let store, window != nil else { return }
        if editingAnnotation == target, editor != nil { return }
        guard finishEditor(commit: true, updateStore: false) else { return }

        let initialText: String
        let worldRect: CGRect
        let bg: NSColor
        let fg: NSColor
        let fontSize: CGFloat

        switch target {
        case .boundary(let id):
            guard let boundary = store.sheet.boundaries.first(where: { $0.id == id }),
                  let raw = boundaryBounds[id], !raw.isNull else { return }
            let box = AnnotationLayout.boundaryBox(for: raw)
            initialText = boundary.title
            worldRect = boundaryTitlePillRect(for: boundary, box: box)
                ?? CGRect(x: box.minX + 14, y: box.minY - 12, width: 110, height: 24)
            let bColor = NSColor.canvasHex(boundary.borderColor) ?? NSColor.canvasHex(currentPalette.boundaryColor) ?? chromeAccent
            bg = bColor
            fg = contrastingColor(for: bColor)
            fontSize = AnnotationLayout.boundaryFontSize
        case .summary(let id):
            guard let summary = store.sheet.summaries.first(where: { $0.id == id }) else { return }
            initialText = summary.title
            if let label = summaryLabels[id] {
                worldRect = label.rect.insetBy(dx: -8, dy: -4)
            } else if let raw = summaryBounds[id], !raw.isNull {
                worldRect = CGRect(x: raw.maxX + 42, y: raw.midY - 12, width: 110, height: 24)
            } else { return }
            bg = NSColor.canvasHex(summary.topicStyle?.fill) ?? paper
            fg = NSColor.canvasHex(summary.topicStyle?.textColor) ?? ink
            fontSize = AnnotationLayout.summaryFontSize
        case .relationship(let id):
            guard let relation = store.sheet.relationships.first(where: { $0.id == id }),
                  let curve = relationCurves[id] else { return }
            initialText = relation.title
            let mid = relation.lineShape?.lowercased() == "straight"
                ? CGPoint(x: (curve.a.x + curve.b.x) * 0.5, y: (curve.a.y + curve.b.y) * 0.5)
                : curve.point(0.5)
            worldRect = relationshipLabelPillRect(for: relation, curve: curve)
                ?? CGRect(x: mid.x - 56, y: mid.y - 13, width: 112, height: 26)
            bg = paper
            fg = ink
            fontSize = 12
        case .callout(let topicID):
            guard let node = nodes[topicID], let callout = callouts[topicID] else { return }
            initialText = node.topic.callout ?? ""
            let previewOffset = (dragCalloutTopicID == topicID ? dragCalloutPreviewOffset : nil) ?? .zero
            worldRect = callout.body.offsetBy(dx: previewOffset.x, dy: previewOffset.y)
            bg = NSColor.canvasHex(node.topic.calloutStyle?.fill)
                ?? NSColor.canvasHex(currentPalette.calloutFill) ?? paper
            fg = NSColor.canvasHex(node.topic.calloutStyle?.textColor)
                ?? NSColor.canvasHex(currentPalette.calloutText) ?? ink
            fontSize = AnnotationLayout.calloutFontSize
        }

        let field = CanvasTextEditor(frame: .zero)
        field.string = initialText
        field.font = NSFont.systemFont(
            ofSize: max(CanvasTokens.Editor.annotationMinFontSize,
                        min(CanvasTokens.Editor.annotationMaxFontSize, fontSize * camera.scale)),
            weight: .medium
        )
        field.alignment = .center
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = true
        field.backgroundColor = bg
        field.textColor = fg
        field.insertionPointColor = fg
        field.selectedTextAttributes = editorSelectionAttributes(background: bg, foreground: fg)
        field.textContainerInset = CGSize(width: CanvasTokens.Editor.horizontalInset, height: CanvasTokens.Editor.verticalInset)
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.lineFragmentPadding = 0
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.wantsLayer = true
        field.layer?.cornerRadius = CanvasTokens.Editor.annotationCornerRadius
        field.layer?.borderWidth = CanvasTokens.Editor.borderWidth
        field.layer?.borderColor = chromeAccent.cgColor
        field.setAccessibilityLabel("Edit annotation text")
        field.finish = { [weak self] action in
            guard let self else { return }
            guard self.finishEditor(commit: action != .cancel) else { return }
            self.window?.makeFirstResponder(self)
            self.refresh()
        }
        field.lostFocus = { [weak self, weak field] in
            guard let self, let field, self.editor === field else { return }
            guard self.finishEditor(commit: true) else { return }
            self.refresh()
        }
        field.changed = { [weak self] in self?.positionAnnotationEditor() }

        editingAnnotation = target
        editingAnnotationOriginal = initialText
        editingSheetID = store.sheet.id
        editor = field
        editorWidthFloor = 0
        let screenRect = camera.screen(worldRect)
        let minAnnW = max(CanvasTokens.Editor.minAbsoluteWidth, CanvasTokens.Editor.annotationMinWidth * min(1, camera.scale))
        let minAnnH = max(CanvasTokens.Editor.minAbsoluteHeight, CanvasTokens.Editor.annotationMinHeight * min(1, camera.scale))
        let width = max(minAnnW, screenRect.width)
        let height = max(minAnnH, screenRect.height)
        field.frame = CGRect(x: screenRect.midX - width / 2, y: screenRect.midY - height / 2, width: width, height: height)
        addSubview(field)
        positionAnnotationEditor()
        window?.makeFirstResponder(field)
        let count = (field.string as NSString).length
        field.setSelectedRange(NSRange(location: 0, length: count))
        needsDisplay = true
    }

    func positionAnnotationEditor() {
        guard let editor, let target = editingAnnotation, let store else { return }
        let anchorWorld: CGRect
        switch target {
        case .boundary(let id):
            guard let boundary = store.sheet.boundaries.first(where: { $0.id == id }),
                  let raw = boundaryBounds[id], !raw.isNull else { return }
            let box = AnnotationLayout.boundaryBox(for: raw)
            anchorWorld = boundaryTitlePillRect(for: boundary, box: box)
                ?? CGRect(x: box.minX + 14, y: box.minY - 12, width: 110, height: 24)
        case .summary(let id):
            if let label = summaryLabels[id] { anchorWorld = label.rect.insetBy(dx: -8, dy: -4) }
            else if let raw = summaryBounds[id], !raw.isNull {
                anchorWorld = CGRect(x: raw.maxX + 42, y: raw.midY - 12, width: 110, height: 24)
            } else { return }
        case .relationship(let id):
            guard let relation = store.sheet.relationships.first(where: { $0.id == id }),
                  let curve = relationCurves[id] else { return }
            let mid = relation.lineShape?.lowercased() == "straight"
                ? CGPoint(x: (curve.a.x + curve.b.x) * 0.5, y: (curve.a.y + curve.b.y) * 0.5)
                : curve.point(0.5)
            anchorWorld = relationshipLabelPillRect(for: relation, curve: curve)
                ?? CGRect(x: mid.x - 56, y: mid.y - 13, width: 112, height: 26)
        case .callout(let topicID):
            guard let callout = callouts[topicID] else { return }
            anchorWorld = callout.body
        }
        let screenRect = camera.screen(anchorWorld)
        let minAnnW = max(CanvasTokens.Editor.minAbsoluteWidth, CanvasTokens.Editor.annotationMinWidth * min(1, camera.scale))
        let minAnnH = max(CanvasTokens.Editor.minAbsoluteHeight, CanvasTokens.Editor.annotationMinHeight * min(1, camera.scale))
        let naturalW = ceil(editor.attributedString().size().width) + 22
        let width = min(max(minAnnW, screenRect.width, naturalW), max(140, bounds.width - CanvasTokens.Editor.viewportHorizontalMargin))
        let measured = editor.attributedString().boundingRect(
            with: CGSize(width: max(1, width - CanvasTokens.Editor.horizontalInset * 2), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let lines = editor.string.components(separatedBy: "\n").count
        let fontPt = editor.font?.pointSize ?? 12
        let contentHeight = max(ceil(measured.height), CGFloat(lines) * (fontPt + 5))
        let height = max(minAnnH, screenRect.height, contentHeight + 10)
        let centeredInsetY = max(CanvasTokens.Editor.verticalInset, floor((height - contentHeight) * 0.5))
        editor.textContainerInset = CGSize(width: CanvasTokens.Editor.horizontalInset, height: centeredInsetY)
        let rect = CGRect(x: screenRect.midX - width / 2, y: screenRect.midY - height / 2, width: width, height: height)
        editor.frame = rect
        editor.textContainer?.containerSize = CGSize(width: max(1, rect.width - CanvasTokens.Editor.horizontalInset * 2), height: .greatestFiniteMagnitude)
    }

    func positionEditor(animateResize: Bool = false) {
        if editingAnnotation != nil {
            positionAnnotationEditor()
            return
        }
        if animateResize { sampleEditorFrame(at: motionTime) }
        guard let editor, let id = editingNode, let node = nodes[id] else { return }
        let anchorWorld = editorAnchorWorldRect(for: node)
        var rect = camera.screen(anchorWorld).insetBy(dx: -2, dy: -2)
        let font = topicFont(node.topic.style,
                             size: editorFontSize(for: node.topic, root: id == rootID),
                             root: id == rootID, depth: node.depth)
        if editor.font != font { editor.font = font }
        let insetScale = min(1, max(0.5, camera.scale))
        let insetX = CanvasTokens.Editor.horizontalInset * insetScale
        let insetY = CanvasTokens.Editor.verticalInset * insetScale
        editor.textContainerInset = CGSize(width: insetX, height: insetY)
        let minWidth = max(CanvasTokens.Editor.minAbsoluteWidth, CanvasTokens.Editor.minWidthAtUnitScale * camera.scale)
        let minHeight = max(CanvasTokens.Editor.minAbsoluteHeight, CanvasTokens.Editor.minHeightAtUnitScale * camera.scale)
        let baseWidth = max(minWidth, rect.width)
        let maximumWidth = max(baseWidth, min(CanvasTokens.Editor.maxWidth, bounds.width - CanvasTokens.Editor.viewportHorizontalMargin))
        let naturalWidth = ceil(editor.attributedString().size().width) + insetX * 2 + 6
        let hasEditedText = editor.string != (editingOriginalTitle ?? "")
        // Keep the initial topic width anchored on open, but allow smooth contraction
        // as the user deletes text instead of pinning the box to a stale wide floor.
        let widthFloor = hasEditedText ? minWidth : baseWidth
        let width = min(maximumWidth, max(widthFloor, naturalWidth))
        editorWidthFloor = width / camera.scale
        let textWidth = max(1, width - insetX * 2)
        let measured = editor.attributedString().boundingRect(
            with: CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        // Account for wrapping as well as explicit newlines, including a final
        // empty line being entered by Command-Return.
        let lines = editor.string.components(separatedBy: "\n").count
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let contentHeight = max(ceil(measured.height), CGFloat(lines) * max(lineHeight, font.pointSize + max(2, 4 * insetScale)))
        let heightFloor = hasEditedText ? minHeight : max(minHeight, rect.height)
        let height = max(heightFloor, contentHeight + insetY * 2 + 2)
        // Vertically center single-line (and short multi-line) text inside the editor box.
        let centeredInsetY = max(insetY, floor((height - contentHeight) * 0.5))
        editor.textContainerInset = CGSize(width: insetX, height: centeredInsetY)
        // Grow directionally: rightward for right-side subtopics (anchor minX),
        // leftward for left-side subtopics (anchor maxX), symmetrically for root/org.
        let widthDelta = width - rect.width
        let growthDirection: Int
        if id == rootID || node.parent == nil {
            growthDirection = 0
        } else if let parentID = node.parent, let parentFrame = nodes[parentID]?.frame {
            if abs(node.frame.midX - parentFrame.midX) > 4 {
                growthDirection = node.frame.midX > parentFrame.midX ? 1 : -1
            } else {
                switch node.skeleton {
                case .left, .logicLeft, .treeLeft, .bracketLeft, .fishboneRight:
                    growthDirection = -1
                case .organization, .organizationUp, .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .matrix:
                    growthDirection = 0
                default:
                    growthDirection = 1
                }
            }
        } else {
            growthDirection = 0
        }
        switch growthDirection {
        case 1:
            break
        case -1:
            rect.origin.x -= widthDelta
        default:
            rect.origin.x -= widthDelta * 0.5
        }
        rect.origin.y -= (height - rect.height) * 0.5
        rect.size = CGSize(width: width, height: height)
        let edgeMargin = CanvasTokens.Editor.viewportHorizontalMargin * 0.5
        if rect.width <= bounds.width - edgeMargin * 2 {
            rect.origin.x = max(bounds.minX + edgeMargin, min(bounds.maxX - edgeMargin - rect.width, rect.origin.x))
        }
        let contextIsStable = editorFrameMotion.map {
            $0.owner == ObjectIdentifier(editor) && $0.revision == revision &&
            $0.scale == camera.scale && $0.translation == camera.translation && $0.nodeFrame == node.frame
        } ?? true
        let canAnimate = allowsAnimation && !editor.hasMarkedText() &&
            cameraMotion == nil && sceneMotion == nil && contextIsStable
        if let motion = editorFrameMotion, canAnimate,
           abs(motion.target.minX - rect.minX) < 0.01, abs(motion.target.minY - rect.minY) < 0.01,
           abs(motion.target.width - rect.width) < 0.01, abs(motion.target.height - rect.height) < 0.01 { return }
        let frameChanged = abs(editor.frame.width - rect.width) > 0.25 ||
            abs(editor.frame.height - rect.height) > 0.25 ||
            abs(editor.frame.midX - rect.midX) > 0.25 || abs(editor.frame.midY - rect.midY) > 0.25
        if animateResize, canAnimate, frameChanged {
            editorFrameMotion = EditorFrameMotion(owner: ObjectIdentifier(editor), revision: revision,
                scale: camera.scale, translation: camera.translation, nodeFrame: node.frame,
                start: editor.frame, target: rect, began: max(motionTime, transientSampleTime))
            applyEditorFrame(editor.frame, to: editor)
            startAnimationLink()
        } else {
            editorFrameMotion = nil
            applyEditorFrame(rect, to: editor)
        }
    }

    private func applyEditorFrame(_ rect: CGRect, to editor: CanvasTextEditor) {
        editor.frame = rect
        let horizontalInset = editor.textContainerInset.width * 2
        editor.textContainer?.containerSize = CGSize(width: max(1, rect.width - horizontalInset),
                                                     height: CGFloat.greatestFiniteMagnitude)
    }

    func sampleEditorFrame(at timestamp: CFTimeInterval) {
        guard let motion = editorFrameMotion else { return }
        guard let editor, motion.owner == ObjectIdentifier(editor) else { editorFrameMotion = nil; return }
        guard !editor.hasMarkedText(), motion.revision == revision,
              motion.scale == camera.scale, motion.translation == camera.translation,
              editingNode.flatMap({ nodes[$0]?.frame }) == motion.nodeFrame else {
            editorFrameMotion = nil
            positionEditor()
            return
        }
        let now = max(timestamp, transientSampleTime)
        transientSampleTime = now
        let progress = (now - motion.began) / CanvasTokens.Motion.editorResizeDuration
        let t = CanvasMotionCurve.camera(progress), remainder = 1 - t
        let a = motion.start, b = motion.target
        let rect = CGRect(x: a.minX * remainder + b.minX * t,
                          y: a.minY * remainder + b.minY * t,
                          width: a.width * remainder + b.width * t,
                          height: a.height * remainder + b.height * t)
        applyEditorFrame(rect, to: editor)
        if progress >= 1 { editorFrameMotion = nil }
    }

    @discardableResult
    func finishEditor(commit: Bool, updateStore: Bool = true) -> Bool {
        guard let field = editor else { return true }
        guard !commit || !field.hasMarkedText() else { return false }
        let title = field.string
        let sourceSheet = editingSheetID

        if let annotationTarget = editingAnnotation {
            let original = editingAnnotationOriginal
            editorFrameMotion = nil
            editorWidthFloor = 0
            editor = nil
            editingAnnotation = nil
            editingAnnotationOriginal = nil
            editingSheetID = nil
            field.finish = nil
            field.changed = nil
            field.lostFocus = nil
            field.removeFromSuperview()
            if commit, let store, store.sheet.id == sourceSheet, title != original {
                switch annotationTarget {
                case .boundary(let id):
                    store.updateBoundaryTitle(id, title: title)
                case .summary(let id):
                    store.updateSummary(id, title: title.isEmpty ? "Summary" : title)
                case .relationship(let id):
                    store.updateRelationshipTitle(id, title: title)
                case .callout(let topicID):
                    store.updateCallout(title, on: topicID)
                }
            }
            needsDisplay = true
            return true
        }

        guard let id = editingNode else { return true }
        let originalTitle = editingOriginalTitle
        let canCommit = commit && store?.editingID != nil
        if !commit, updateStore, let store, store.sheet.id == sourceSheet {
            _ = store.cancelInitialEditIfPending(for: id)
        }
        editorFrameMotion = nil
        editorWidthFloor = 0
        editor = nil
        editingNode = nil
        editingSheetID = nil
        editingOriginalTitle = nil
        field.finish = nil
        field.changed = nil
        field.lostFocus = nil
        field.removeFromSuperview()
        if updateStore, store?.editingID == id { store?.editingID = nil }
        if canCommit, let store, store.sheet.id == sourceSheet,
           let current = store.sheet.find(id), current.title == originalTitle,
           current.title != title {
            store.rename(id, title)
        }
        needsDisplay = true
        return true
    }
}
