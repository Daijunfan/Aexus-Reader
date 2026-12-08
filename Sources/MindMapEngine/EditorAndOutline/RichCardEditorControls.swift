import SwiftUI
import AppKit
import AexusCore

// MARK: - Continuous paper dividers, for the rich card editor

struct ReaderCardStreamHairlineDivider: View {
    let color: Color

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: AexusTokens.Stroke.hairline)
            .accessibilityHidden(true)
    }
}

// MARK: - Crisp 1.38pt Monochrome Vector Glyphs Dedicated to Card Inspector Toolbar & Links

struct ReaderInspectorSigmaGlyph: View {
    var size: CGFloat = 13
    var lineWidth: CGFloat = 1.38

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            var p = Path()
            p.move(to: CGPoint(x: w * 0.78, y: h * 0.20))
            p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.20))
            p.addLine(to: CGPoint(x: w * 0.54, y: h * 0.50))
            p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.80))
            p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.80))
            ctx.stroke(
                p,
                with: .foreground,
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: size, height: size)
    }
}

struct ReaderCrossLinkDirectionGlyph: View {
    let style: CrossLinkStyle
    let isOutgoing: Bool
    var size: CGFloat = 11
    var lineWidth: CGFloat = 1.35

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            var p = Path()
            if style == .bidirectional {
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.50))
                p.move(to: CGPoint(x: w * 0.34, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.72))
                p.move(to: CGPoint(x: w * 0.66, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.66, y: h * 0.72))
            } else if isOutgoing {
                p.move(to: CGPoint(x: w * 0.20, y: h * 0.80))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.20))
                p.move(to: CGPoint(x: w * 0.46, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.54))
            } else {
                p.move(to: CGPoint(x: w * 0.80, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.20, y: h * 0.80))
                p.move(to: CGPoint(x: w * 0.20, y: h * 0.46))
                p.addLine(to: CGPoint(x: w * 0.20, y: h * 0.80))
                p.addLine(to: CGPoint(x: w * 0.54, y: h * 0.80))
            }
            ctx.stroke(p, with: .foreground, style: stroke)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Hover-aware inspector controls

struct ReaderInspectorPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    init() {}

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.62 : 1) : 0.36)
    }
}

struct ReaderInspectorIconButton<Label: View>: View {
    let palette: AexusThemePalette
    var isActive: Bool = false
    var isDestructive: Bool = false
    var size: CGFloat = 24
    let helpText: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered: Bool = false

    init(
        palette: AexusThemePalette,
        isActive: Bool = false,
        isDestructive: Bool = false,
        size: CGFloat = 24,
        helpText: String,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.palette = palette
        self.isActive = isActive
        self.isDestructive = isDestructive
        self.size = size
        self.helpText = helpText
        self.action = action
        self.label = label
    }

    var body: some View {
        let fg: Color = {
            if isDestructive && isHovered {
                return palette.statusDanger.color
            }
            if isActive {
                return palette.accent.color
            }
            return isHovered ? palette.primaryText.color : palette.secondaryText.color
        }()

        let bg: Color = {
            if isActive {
                return palette.selectionFill.color
            }
            return isHovered ? palette.hoverFill.color : Color.clear
        }()

        Button(action: action) {
            label()
                .foregroundStyle(fg)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                        .fill(bg)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(ReaderInspectorPressStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(helpText)
        .help(helpText)
    }
}

struct ReaderInspectorBottomToolButton<Glyph: View>: View {
    let title: String
    let palette: AexusThemePalette
    var isActive: Bool = false
    let helpText: String
    let action: () -> Void
    @ViewBuilder let glyph: () -> Glyph

    @State private var isHovered: Bool = false

    init(
        title: String,
        palette: AexusThemePalette,
        isActive: Bool = false,
        helpText: String,
        action: @escaping () -> Void,
        @ViewBuilder glyph: @escaping () -> Glyph
    ) {
        self.title = title
        self.palette = palette
        self.isActive = isActive
        self.helpText = helpText
        self.action = action
        self.glyph = glyph
    }

    var body: some View {
        Button(action: action) {
            glyph()
                .foregroundStyle(isActive ? palette.accent.color : (isHovered ? palette.primaryText.color : palette.secondaryText.color))
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                        .fill(isActive ? palette.selectionFill.color : (isHovered ? palette.hoverFill.color : Color.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(ReaderInspectorPressStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .help(helpText)
    }
}

struct ReaderInlineTagToken: View {
    let tag: String
    let palette: AexusThemePalette
    let onRemove: () -> Void

    var body: some View {
        let displayTag = tag.hasPrefix("#") ? tag : "#\(tag)"
        Text(displayTag)
            .font(AexusTokens.Typography.cardBody)
            .foregroundStyle(palette.accent.color)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .contextMenu {
                Button("移除标签", role: .destructive) {
                    onRemove()
                }
            }
            .accessibilityLabel(displayTag)
            .help("右键移除标签 \(displayTag)")
    }
}

struct ReaderPopoverMenuRow: View {
    let title: String
    let palette: AexusThemePalette
    var iconKind: ReaderIconKind? = nil
    var isDestructive: Bool = false
    let action: () -> Void

    @State private var isHovered: Bool = false

    init(
        title: String,
        palette: AexusThemePalette,
        iconKind: ReaderIconKind? = nil,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.palette = palette
        self.iconKind = iconKind
        self.isDestructive = isDestructive
        self.action = action
    }

    var body: some View {
        let fg = isDestructive ? palette.statusDanger.color : palette.primaryText.color
        Button(role: isDestructive ? .destructive : nil, action: action) {
            HStack(spacing: AexusTokens.Spacing.xs) {
                if let iconKind {
                    ReaderIcon(iconKind, size: 12, lineWidth: 1.38)
                        .foregroundStyle(isDestructive ? palette.statusDanger.color : palette.secondaryText.color)
                }
                Text(title)
                    .font(.system(size: AexusTokens.FontSize.cardBody, weight: .regular))
                    .foregroundStyle(fg)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, AexusTokens.Spacing.sm)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                    .fill(isHovered ? palette.hoverFill.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(ReaderInspectorPressStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
    }
}

// MARK: - Native AppKit Selectable & Editable Text View for Direct Drag-Select -> {{cN::Cloze}}

struct ReaderSelectableExcerptTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let fontSize: CGFloat
    let textColor: NSColor
    let selectionHighlightColor: NSColor
    @Binding var selectedRange: NSRange
    var onTextCommit: (() -> Void)? = nil

    init(
        text: Binding<String>,
        isEditable: Bool,
        fontSize: CGFloat,
        textColor: NSColor,
        selectionHighlightColor: NSColor,
        selectedRange: Binding<NSRange>,
        onTextCommit: (() -> Void)? = nil
    ) {
        self._text = text
        self.isEditable = isEditable
        self.fontSize = fontSize
        self.textColor = textColor
        self.selectionHighlightColor = selectionHighlightColor
        self._selectedRange = selectedRange
        self.onTextCommit = onTextCommit
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = ReaderInnerClozeNSTextView()
        tv.drawsBackground = false
        tv.backgroundColor = .clear
        tv.isEditable = isEditable
        tv.isSelectable = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 2, height: 4)
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        tv.textColor = textColor
        tv.insertionPointColor = textColor
        tv.selectedTextAttributes = [
            .backgroundColor: selectionHighlightColor,
            .foregroundColor: textColor
        ]
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 264, height: CGFloat.greatestFiniteMagnitude)
        tv.string = text
        tv.delegate = context.coordinator

        scroll.documentView = tv
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        if tv.isEditable != isEditable {
            tv.isEditable = isEditable
        }
        if tv.textColor != textColor {
            tv.textColor = textColor
            tv.insertionPointColor = textColor
        }
        tv.selectedTextAttributes = [
            .backgroundColor: selectionHighlightColor,
            .foregroundColor: textColor
        ]
        let selectionWasRequested = context.coordinator.lastObservedSelection != selectedRange
        context.coordinator.lastObservedSelection = selectedRange
        if tv.string != text || (selectionWasRequested && tv.selectedRange() != selectedRange) {
            let textLength = (text as NSString).length
            let location = max(0, min(selectedRange.location, textLength))
            let length = max(0, min(selectedRange.length, textLength - location))
            context.coordinator.isProgrammaticSync = true
            if tv.string != text { tv.string = text }
            tv.setSelectedRange(NSRange(location: location, length: length))
            context.coordinator.isProgrammaticSync = false
            context.coordinator.synchronizeSelection()
        }
    }

    final class ReaderInnerClozeNSTextView: NSTextView {
        override var acceptsFirstResponder: Bool { true }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ReaderSelectableExcerptTextView
        weak var textView: NSTextView?
        var isProgrammaticSync: Bool = false
        var lastObservedSelection: NSRange = NSRange(location: 0, length: 0)

        init(parent: ReaderSelectableExcerptTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticSync, let tv = textView else { return }
            let updated = tv.string
            if parent.text != updated {
                parent.text = updated
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isProgrammaticSync else { return }
            synchronizeSelection()
        }

        func synchronizeSelection() {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isProgrammaticSync, let textView = self.textView else { return }
                // A pending binding change is an external edit request; updateNSView owns it.
                guard self.parent.selectedRange == self.lastObservedSelection,
                      textView.string == self.parent.text else { return }
                let range = textView.selectedRange()
                self.lastObservedSelection = range
                if self.parent.selectedRange != range {
                    self.parent.selectedRange = range
                }
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.onTextCommit?()
        }
    }
}
