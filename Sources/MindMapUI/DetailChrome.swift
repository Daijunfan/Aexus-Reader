import SwiftUI
import AppKit

/// Local detail-surface components use the same global chrome and motion tokens.
/// They deliberately carry no document state or action routing.
@MainActor
struct DetailActionStyle: ButtonStyle {
    var prominent = false
    var selected = false
    var compact = false

    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @State private var hovered = false

    init(prominent: Bool = false, selected: Bool = false, compact: Bool = false) {
        self.prominent = prominent
        self.selected = selected
        self.compact = compact
    }

    private var motionDisabled: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MindMapTheme.Typography.control)
            .padding(.horizontal, compact ? MindMapTheme.Spacing.xs : MindMapTheme.Spacing.md)
            .frame(minWidth: compact ? MindMapTheme.Metrics.minimumHitTarget : 56,
                   minHeight: MindMapTheme.Metrics.minimumHitTarget)
            .foregroundStyle(prominent ? Color.white :
                             configuration.role == .destructive ? Color(nsColor: .systemRed) :
                             selected ? surface.selection : surface.primaryText)
            .background {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .fill(prominent ? surface.selection :
                          configuration.isPressed && enabled ? surface.pressedFill :
                          selected ? surface.selectionSurface :
                          hovered && enabled ? surface.hoverFill : surface.panel)
            }
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(prominent ? Color.clear :
                                  selected ? surface.selection.opacity(0.7) : surface.border,
                                  lineWidth: selected ? MindMapTheme.Stroke.border
                                  : MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.88 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && enabled && !motionDisabled ? 0.98 : 1)
            .onHover { hovered = $0 && enabled }
            .mindMapPointingHand(enabled)
            .onChange(of: enabled) { _, isEnabled in
                if !isEnabled { hovered = false }
            }
            .onDisappear { hovered = false }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: hovered)
            .animation(MindMapMotion.animation(MindMapMotion.press, reduceMotion: motionDisabled), value: configuration.isPressed)
            .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: selected)
            .transaction { transaction in
                if motionDisabled {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

@MainActor
struct DetailFieldChrome: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @FocusState private var focused: Bool

    private var motionDisabled: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(MindMapTheme.Typography.control)
            .foregroundStyle(surface.primaryText)
            .tint(surface.selection)
            .focused($focused)
            .padding(.horizontal, MindMapTheme.Spacing.md)
            .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
            .background(surface.panel, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(focused ? surface.selection : surface.border,
                                  lineWidth: focused ? MindMapTheme.Stroke.border : MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: focused)
            .transaction { transaction in
                if motionDisabled {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

struct DetailCardChrome: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapSurfacePalette) private var surface

    func body(content: Content) -> some View {
        content
            .background(surface.panel, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.card, style: .continuous)
                    .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
    }
}

struct DetailHairline: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapSurfacePalette) private var surface

    var body: some View {
        Rectangle()
            .fill(surface.separator)
            .frame(height: MindMapTheme.hairline(for: displayScale))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Captures the detail surface's own host without retaining or activating it.
@MainActor
final class DetailHostWindowReference: ObservableObject {
    private weak var owner: NSView?
    private(set) weak var window: NSWindow?

    fileprivate func bind(to view: NSView) {
        owner = view
        window = view.window
    }

    fileprivate func update(from view: NSView) {
        guard owner === view else { return }
        window = view.window
    }

    fileprivate func unbind(from view: NSView) {
        guard owner === view else { return }
        owner = nil
        window = nil
    }
}

@MainActor
struct DetailHostWindowReader: NSViewRepresentable {
    let reference: DetailHostWindowReference

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.bind(to: reference)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.bind(to: reference)
    }

    static func dismantleNSView(_ nsView: NativeView, coordinator: ()) {
        nsView.unbind()
    }

    @MainActor
    final class NativeView: NSView {
        private weak var reference: DetailHostWindowReference?

        override var acceptsFirstResponder: Bool { false }
        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func bind(to reference: DetailHostWindowReference) {
            if self.reference !== reference { self.reference?.unbind(from: self) }
            self.reference = reference
            reference.bind(to: self)
        }

        func unbind() {
            reference?.unbind(from: self)
            reference = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.update(from: self)
        }
    }
}


/// Reassembles Foundation's attributed table runs without changing their text.
/// The parsers retain non-table fallback blocks when a fragment lacks metadata.
struct DetailMarkdownTable {
    enum ColumnAlignment {
        case left, center, right
    }

    struct Fragment {
        let tableID: Int
        fileprivate let columns: [ColumnAlignment]
        fileprivate let rowID: Int
        fileprivate let rowIndex: Int
        fileprivate let isHeader: Bool
        fileprivate let columnIndex: Int
        fileprivate let text: AttributedString

        init?(text: AttributedString, components: [PresentationIntent.IntentType]) {
            var table: (id: Int, columns: [PresentationIntent.TableColumn])?
            var row: (id: Int, index: Int, header: Bool)?
            var column: Int?
            // Foundation can supply inner-to-outer or outer-to-inner components.
            // Ignore surrounding paragraph/list/quote intents; never infer cells
            // by splitting the visible text on pipes or whitespace.
            for component in components {
                switch component.kind {
                case .table(let columns):
                    guard table == nil, !columns.isEmpty else { return nil }
                    table = (component.identity, columns)
                case .tableHeaderRow:
                    guard row == nil else { return nil }
                    row = (component.identity, 0, true)
                case .tableRow(let index):
                    guard row == nil, index > 0 else { return nil }
                    row = (component.identity, index, false)
                case .tableCell(let index):
                    guard column == nil, index >= 0 else { return nil }
                    column = index
                default:
                    break
                }
            }
            guard let table, let row, let column, column < table.columns.count else { return nil }
            self.tableID = table.id
            self.columns = table.columns.map { value in
                switch value.alignment {
                case .left: return .left
                case .center: return .center
                case .right: return .right
                @unknown default: return .left
                }
            }
            self.rowID = row.id
            self.rowIndex = row.index
            self.isHeader = row.header
            self.columnIndex = column
            self.text = text
        }
    }

    struct Row: Identifiable {
        struct ID: Hashable {
            let identity: Int
            let index: Int
            let header: Bool
        }
        let id: ID
        var cells: [Int: AttributedString] = [:]
        var isHeader: Bool { id.header }
    }

    let tableID: Int
    private(set) var columns: [ColumnAlignment]
    private var rows: [Row] = []
    private var rowOffsets: [Row.ID: Int] = [:]

    init(fragment: Fragment) {
        tableID = fragment.tableID
        columns = fragment.columns
        append(fragment)
    }

    mutating func append(_ fragment: Fragment) {
        // Both note parsers group fragments by this identity before appending.
        guard fragment.tableID == tableID else { return }
        if fragment.columns.count > columns.count {
            columns.append(contentsOf: fragment.columns.dropFirst(columns.count))
        }
        let id = Row.ID(identity: fragment.rowID, index: fragment.rowIndex, header: fragment.isHeader)
        let offset: Int
        if let existing = rowOffsets[id] {
            offset = existing
        } else {
            offset = rows.count
            rows.append(Row(id: id))
            rowOffsets[id] = offset
        }
        // Multiple attributed runs in one cell concatenate without inserted
        // separators, so links, emphasis, code and original line breaks survive.
        rows[offset].cells[fragment.columnIndex, default: AttributedString()].append(fragment.text)
    }

    var orderedRows: [Row] {
        rows.enumerated().sorted { left, right in
            if left.element.isHeader != right.element.isHeader { return left.element.isHeader }
            if left.element.id.index != right.element.id.index {
                return left.element.id.index < right.element.id.index
            }
            return left.offset < right.offset
        }.map(\.element)
    }
}

private struct DetailMarkdownTableHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A compact shared-column table. Its caller owns vertical scrolling; only wide
/// tables scroll here. Measurement is confined to the already-sized Grid.
@MainActor
struct DetailMarkdownTableView: View {
    let table: DetailMarkdownTable
    @Environment(\.displayScale) private var displayScale
    @State private var measuredHeight: CGFloat = 0

    private var hairline: CGFloat { MindMapTheme.hairline(for: displayScale) }

    var body: some View {
        let rows = table.orderedRows
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(rows) { row in
                    GridRow(alignment: .top) {
                        ForEach(table.columns.indices, id: \.self) { column in
                            cell(row.cells[column] ?? AttributedString(),
                                 alignment: table.columns[column], header: row.isHeader)
                                .overlay(alignment: .trailing) {
                                    if column < table.columns.count - 1 {
                                        Rectangle().fill(MindMapTheme.separator).frame(width: hairline)
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
                                .overlay(alignment: .bottom) {
                                    if row.id != rows.last?.id {
                                        Rectangle().fill(MindMapTheme.separator).frame(height: hairline)
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
                                .gridColumnAlignment(horizontalAlignment(table.columns[column]))
                        }
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .background(MindMapTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(MindMapTheme.border, lineWidth: hairline)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: DetailMarkdownTableHeightKey.self,
                                           value: geometry.size.height)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(.bottom, MindMapTheme.Spacing.lg)
        }
        .scrollIndicators(.automatic)
        .frame(height: max(CGFloat(rows.count) * MindMapTheme.Metrics.minimumHitTarget,
                           measuredHeight) + MindMapTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(MindMapTheme.controlAccent)
        .textSelection(.enabled)
        .onPreferenceChange(DetailMarkdownTableHeightKey.self) { height in
            guard height.isFinite, height > 0 else { return }
            Task { @MainActor in
                let next = height.rounded(.up)
                if abs(measuredHeight - next) > 0.25 { measuredHeight = next }
            }
        }
    }

    private func cell(_ text: AttributedString, alignment: DetailMarkdownTable.ColumnAlignment,
                      header: Bool) -> some View {
        Text(text)
            .font(header ? MindMapTheme.Typography.control.weight(.semibold) : MindMapTheme.Typography.control)
            .multilineTextAlignment(textAlignment(alignment))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .padding(.vertical, MindMapTheme.Spacing.xs)
            .frame(minWidth: MindMapTheme.Metrics.minimumHitTarget * 2,
                   maxWidth: MindMapTheme.Metrics.minimumHitTarget * 8,
                   minHeight: MindMapTheme.Metrics.minimumHitTarget,
                   maxHeight: .infinity, alignment: frameAlignment(alignment))
            .background(header ? MindMapTheme.controlFill : .clear)
    }

    private func horizontalAlignment(_ alignment: DetailMarkdownTable.ColumnAlignment) -> HorizontalAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func textAlignment(_ alignment: DetailMarkdownTable.ColumnAlignment) -> TextAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func frameAlignment(_ alignment: DetailMarkdownTable.ColumnAlignment) -> Alignment {
        switch alignment {
        case .left: return .topLeading
        case .center: return .top
        case .right: return .topTrailing
        }
    }
}
