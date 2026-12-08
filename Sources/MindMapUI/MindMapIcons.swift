import SwiftUI

/// The shared chrome icon family. Every glyph is authored in a 20-point grid,
/// uses 1.45-point rounded strokes and inherits the surrounding semantic ink.
public struct MindMapIcon: View {
    public enum Name: String, CaseIterable, Sendable {
        case file, templates, structure, topic, subtopic, parent, relationship, boundary, summary, callout
        case insert, marker, undo, redo, more, outline, tasks, pitch, zen, search, format, focus, minimap
        case fit, minus, plus, chevronDown, chevronUp, chevronLeft, chevronRight, sheets, close, check
        case link, notes, image, equation, settings, palette, calendar, timer, play, pause, reset, grid
        case sidebar, document, edit, collapse, expand, warning, info, eye, eyeOff, lock, export, folder
        case list, checkbox, arrowRight, arrowLeft, arrowUp, arrowDown, alignLeft, alignCenter, alignRight
        case alignJustify, bold, italic, underline, strike, person, trash, heart, star, flag, zoomIn, zoomOut
        case checkCircle, closeCircle, filter, duplicate, drive, plusSquare, calendarAdd, listIndent
        case cut, copy, paste, help, globe, inbox, sort, color, line, shape, text, pin
        case save, documentAdd, tag, timeline, numberedList, tree, bulb, package, target, book, gears, team, clock
        case dot, progress, diamond, floatingTopic, circle, brush
        case home, folderOpen
        case sticker, label, hyperlink, copyStyle, pasteStyle
        case gridView, listView, today, presenter, pomodoro, print, importFile, mindMap
        case code, copyImage
    }

    public let name: Name
    public let size: CGFloat

    public init(_ name: Name, size: CGFloat = MindMapTheme.Metrics.icon) {
        self.name = name
        // Validate before SwiftUI receives the frame; the drawing guard is later.
        // Zero remains a deliberate empty size, and valid sizes keep their scale.
        self.size = size.isFinite ? max(0, size) : MindMapTheme.Metrics.icon
    }

    /// Migration bridge for the existing toolbar glyph keys and system-image
    /// names. New call sites should prefer the typed initializer.
    public init(_ legacyName: String, size: CGFloat = MindMapTheme.Metrics.icon) {
        self.init(Self.resolve(legacyName), size: size)
    }

    public var body: some View {
        // Geometry is immutable in its authoring grid; color and scale still
        // resolve per instance without rebuilding every Bézier on each hover.
        let drawing = Self.cachedDrawing(name)
        Canvas { context, dimensions in
            guard dimensions.width.isFinite, dimensions.height.isFinite,
                  dimensions.width > 0, dimensions.height > 0 else { return }
            let scale = min(dimensions.width, dimensions.height) / 20
            guard scale.isFinite, scale > 0 else { return }
            var ink = context
            ink.translateBy(x: (dimensions.width - 20 * scale) / 2,
                            y: (dimensions.height - 20 * scale) / 2)
            ink.scaleBy(x: scale, y: scale)
            // Transform the drawing context, keeping both cached paths intact.
            ink.stroke(drawing.stroke, with: .foreground,
                       style: StrokeStyle(lineWidth: MindMapTheme.Stroke.icon,
                                          lineCap: .round, lineJoin: .round))
            ink.fill(drawing.fill, with: .foreground)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func resolve(_ key: String) -> Name {
        if let name = Name(rawValue: key) { return name }
        switch key {
        case "house", "house.fill", "house.circle", "house.circle.fill": return .home
        case "folder.fill": return .folder
        case "folder.open", "folder.open.fill": return .folderOpen
        case "clock.arrow.circlepath": return .clock
        case "doc", "doc.text", "doc.plaintext": return .file
        case "doc.badge.plus": return .documentAdd
        case "square.stack", "square.stack.3d.up": return .sheets
        case "arrow.left.and.right": return .relationship
        case "rectangle.dashed": return .floatingTopic
        case "curlybraces": return .summary
        case "bubble.left", "bubble.left.fill": return .callout
        case "tag.fill": return .tag
        case "chart.bar.xaxis", "chart.bar": return .timeline
        case "list.number": return .numberedList
        case "arrow.triangle.branch": return .tree
        case "lightbulb", "lightbulb.fill": return .bulb
        case "shippingbox", "shippingbox.fill": return .package
        case "book.fill", "book.closed": return .book
        case "gearshape", "gearshape.2": return .gears
        case "person.3", "person.2.fill", "person.3.fill": return .team
        case "clock.fill": return .clock
        case "circle.fill": return .dot
        case "circle.lefthalf.filled", "circle.righthalf.filled": return .progress
        case "square.on.circle": return .shape
        case "paintbrush", "paintbrush.pointed": return .brush
        case "square.grid.2x2", "square.grid.3x3", "rectangle.3.group": return .grid
        case "plus.square", "plus.app": return .plusSquare
        case "point.3.connected.trianglepath.dotted": return .structure
        case "point.topleft.down.to.point.bottomright.curvepath", "arrow.turn.down.right": return .subtopic
        case "arrow.turn.up.left": return .parent
        case "arrow.uturn.backward", "arrow.uturn.left": return .undo
        case "arrow.uturn.forward", "arrow.uturn.right": return .redo
        case "arrow.counterclockwise", "arrow.clockwise": return .reset
        case "ellipsis", "ellipsis.circle", "ellipsis.circle.fill": return .more
        case "list.bullet.indent": return .listIndent
        case "list.bullet", "list.bullet.rectangle": return .outline
        case "checklist", "list.bullet.clipboard": return .tasks
        case "moon.stars", "moon", "moon.fill": return .zen
        case "magnifyingglass", "doc.text.magnifyingglass": return .search
        case "slider.horizontal.3", "slider.horizontal.2.square": return .settings
        case "sidebar.right", "sidebar.left", "sidebar.leading", "sidebar.trailing": return .sidebar
        case "scope", "dot.scope", "cursorarrow.click.2": return .focus
        case "arrow.up.left.and.arrow.down.right", "arrow.down.right.and.arrow.up.left", "arrow.up.left.and.down.right.magnifyingglass": return .fit
        case "plus.magnifyingglass": return .zoomIn
        case "minus.magnifyingglass": return .zoomOut
        case "chevron.down", "chevron": return .chevronDown
        case "chevron.up": return .chevronUp
        case "chevron.left": return .chevronLeft
        case "chevron.right": return .chevronRight
        case "chevron.down.2", "arrow.down.to.line": return .expand
        case "chevron.up.2", "arrow.up.to.line": return .collapse
        case "chevron.up.chevron.down", "arrow.up.arrow.down": return .sort
        case "xmark": return .close
        case "xmark.circle.fill", "xmark.circle": return .closeCircle
        case "checkmark": return .check
        case "checkmark.circle.fill", "checkmark.circle": return .checkCircle
        case "note.text", "text.bubble": return .notes
        case "photo", "photo.on.rectangle", "photo.badge.plus": return .image
        case "function", "sum", "x.squareroot": return .equation
        case "paintpalette", "paintpalette.fill": return .palette
        case "calendar.badge.plus": return .calendarAdd
        case "play.fill", "play.circle": return .play
        case "pause.fill", "pause.circle": return .pause
        case "eye.slash", "eye.slash.fill": return .eyeOff
        case "exclamationmark.circle", "exclamationmark.triangle": return .warning
        case "info.circle", "info.circle.fill": return .info
        case "square.on.square", "doc.on.doc": return .duplicate
        case "internaldrive", "externaldrive": return .drive
        case "line.3.horizontal.decrease.circle", "line.3.horizontal.decrease": return .filter
        case "square.and.arrow.up", "arrow.up.doc": return .export
        case "square.and.arrow.down", "arrow.down.doc", "arrow.down.to.line.compact": return .save
        case "pencil", "square.and.pencil": return .edit
        case "trash.fill": return .trash
        case "person.fill", "person.crop.circle": return .person
        case "person.2": return .team
        case "arrow.right": return .arrowRight
        case "arrow.left": return .arrowLeft
        case "arrow.up": return .arrowUp
        case "arrow.down": return .arrowDown
        case "text.alignleft": return .alignLeft
        case "text.aligncenter": return .alignCenter
        case "text.alignright": return .alignRight
        case "text.justify": return .alignJustify
        case "strikethrough": return .strike
        case "checkmark.square", "checkmark.square.fill": return .checkbox
        case "questionmark.circle": return .help
        case "scissors": return .cut
        case "clipboard", "doc.on.clipboard": return .paste
        case "drop", "eyedropper": return .color
        case "line.diagonal": return .line
        case "rectangle", "square": return .shape
        case "textformat", "textformat.size": return .text
        case "pin.fill": return .pin
        case "face.smiling", "sparkles": return .sticker
        case "tag": return .label
        case "link", "link.circle": return .hyperlink
        case "printer", "printer.fill": return .print
        case "square.and.arrow.down.on.square": return .importFile
        case "rectangle.grid.2x2": return .gridView
        case "list.dash": return .listView
        case "calendar.badge.clock": return .today
        case "play.rectangle.on.rectangle": return .presenter
        case "timer": return .pomodoro
        case "brain.head.profile": return .mindMap
        case "chevron.left.forwardslash.chevron.right": return .code
        case "photo.on.rectangle.angled": return .copyImage
        default: return .more
        }
    }

    private struct Drawing {
        var stroke = Path()
        var fill = Path()
    }

    // Name is a finite enum. Lazy construction avoids paying for unused glyphs
    // when the first toolbar appears, and the cache can never grow with documents.
    @MainActor private static var drawingCache: [Name: Drawing] = [:]

    @MainActor
    private static func cachedDrawing(_ name: Name) -> Drawing {
        if let cached = drawingCache[name] { return cached }
        let value = drawing(name)
        drawingCache[name] = value
        return value
    }

    private static func drawing(_ name: Name) -> Drawing {
        var d = Drawing()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func line(_ coordinates: [CGFloat], closed: Bool = false) {
            guard coordinates.count >= 4 else { return }
            d.stroke.move(to: pt(coordinates[0], coordinates[1]))
            for i in stride(from: 2, to: coordinates.count - 1, by: 2) {
                d.stroke.addLine(to: pt(coordinates[i], coordinates[i + 1]))
            }
            if closed { d.stroke.closeSubpath() }
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 1.8) {
            d.stroke.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h),
                                    cornerSize: CGSize(width: r, height: r))
        }
        func fillRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 1.6) {
            d.fill.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h),
                                  cornerSize: CGSize(width: r, height: r))
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            d.stroke.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat = 0.95) {
            d.fill.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        func curve(_ x: CGFloat, _ y: CGFloat, _ c1x: CGFloat, _ c1y: CGFloat,
                   _ c2x: CGFloat, _ c2y: CGFloat, _ ex: CGFloat, _ ey: CGFloat) {
            d.stroke.move(to: pt(x, y))
            d.stroke.addCurve(to: pt(ex, ey), control1: pt(c1x, c1y), control2: pt(c2x, c2y))
        }
        func plus(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            line([x-r,y,x+r,y]); line([x,y-r,x,y+r])
        }
        func check(_ x: CGFloat = 0, _ y: CGFloat = 0) {
            line([5.6+x,10.1+y,8.6+x,13.1+y,14.8+x,6.9+y])
        }
        func cross(_ x: CGFloat = 10, _ y: CGFloat = 10, _ r: CGFloat = 4.4) {
            line([x-r,y-r,x+r,y+r]); line([x+r,y-r,x-r,y+r])
        }
        func arrow(_ direction: Name) {
            switch direction {
            case .arrowLeft: line([15.7,10,4.3,10,9,5.3]); line([4.3,10,9,14.7])
            case .arrowUp: line([10,15.7,10,4.3,5.3,9]); line([10,4.3,14.7,9])
            case .arrowDown: line([10,4.3,10,15.7,5.3,11]); line([10,15.7,14.7,11])
            default: line([4.3,10,15.7,10,11,5.3]); line([15.7,10,11,14.7])
            }
        }
        switch name {
        case .home:
            line([2.3,9.1,10,2.7,17.7,9.1])
            line([4.5,7.4,4.5,17.2,8.2,17.2,8.2,11.6,11.8,11.6,11.8,17.2,15.5,17.2,15.5,7.4])
        case .folderOpen:
            line([2.4,15.9,2.4,4.1,7.9,4.1,10,6.2,16.8,6.2,16.8,8.6])
            line([2.4,15.9,5.3,8.6,18.1,8.6,15.4,15.9],closed:true)
        case .file, .document:
            line([4.7,2,11.8,2,16,6.2,16,18,4.7,18], closed: true)
            line([11.8,2,11.8,6.2,16,6.2]); line([7.4,10,13.3,10]); line([7.4,13.5,12,13.5])
        case .templates:
            rect(2.5,2.5,6,8.6,1.1); rect(11.5,2.5,6,5,1.1)
            rect(2.5,14,6,3.5,1.1); rect(11.5,10.5,6,7,1.1)
        case .grid:
            rect(2.4,2.4,6.2,6.2); rect(11.4,2.4,6.2,6.2)
            rect(2.4,11.4,6.2,6.2); rect(11.4,11.4,6.2,6.2)
        case .structure:
            rect(1.8,7.7,5.5,4.6); rect(12.6,2.2,5.6,4.5); rect(12.6,13.3,5.6,4.5)
            line([7.3,10,9.8,10,9.8,4.45,12.6,4.45]); line([9.8,10,9.8,15.55,12.6,15.55])
        case .topic:
            // Sibling topic (same level): vertical bracket uniting solid existing node above hollow new sibling
            line([2.8, 5.2, 2.8, 14.8])
            line([2.8, 5.2, 6.2, 5.2])
            line([2.8, 14.8, 6.2, 14.8])
            fillRect(6.2, 2.7, 11.4, 5.0, 1.5)
            rect(6.2, 12.2, 11.4, 5.2, 1.5)
        case .subtopic:
            // Child subtopic (deeper level): solid parent on left branching horizontally into hollow new child
            fillRect(1.8, 6.6, 5.4, 6.8, 1.6)
            line([7.2, 10.0, 11.0, 10.0])
            rect(11.0, 6.6, 7.2, 6.8, 1.6)
        case .parent:
            let flip = name == .parent
            let y1: CGFloat = flip ? 13.1 : 2.2, y2: CGFloat = flip ? 2.2 : 13.1
            rect(2, y1, 6.1, 4.7); rect(12, y2, 6, 4.7)
            line([5.05,y1+4.7/2,9.8,y1+4.7/2,9.8,y2+4.7/2,12,y2+4.7/2])
            plus(15.2, flip ? 14.8 : 5.1, 2.4)
        case .relationship:
            dot(3.2,11.5,1.7)
            curve(3.2,11.5,7.4,3.3,13.3,4,16.5,11.7)
            d.fill.move(to: pt(13.4,11.3))
            d.fill.addLine(to: pt(18.3,10.4)); d.fill.addLine(to: pt(16.8,15.1))
            d.fill.closeSubpath()
        case .boundary:
            d.stroke.move(to: pt(8,3)); d.stroke.addLine(to: pt(5,3))
            d.stroke.addQuadCurve(to: pt(3,5), control: pt(3,3)); d.stroke.addLine(to: pt(3,8))
            d.stroke.move(to: pt(12,3)); d.stroke.addLine(to: pt(15,3))
            d.stroke.addQuadCurve(to: pt(17,5), control: pt(17,3)); d.stroke.addLine(to: pt(17,8))
            d.stroke.move(to: pt(3,12)); d.stroke.addLine(to: pt(3,15))
            d.stroke.addQuadCurve(to: pt(5,17), control: pt(3,17)); d.stroke.addLine(to: pt(8,17))
            d.stroke.move(to: pt(12,17)); d.stroke.addLine(to: pt(15,17))
            d.stroke.addQuadCurve(to: pt(17,15), control: pt(17,17)); d.stroke.addLine(to: pt(17,12))
            line([7,10,13,10])
        case .summary:
            d.stroke.move(to: pt(3.2,2.8))
            d.stroke.addQuadCurve(to: pt(5.3,5.2), control: pt(5.3,2.8))
            d.stroke.addLine(to: pt(5.3,7.5)); d.stroke.addQuadCurve(to: pt(7.4,10), control: pt(5.3,10))
            d.stroke.addQuadCurve(to: pt(5.3,12.5), control: pt(5.3,10))
            d.stroke.addLine(to: pt(5.3,14.8)); d.stroke.addQuadCurve(to: pt(3.2,17.2), control: pt(5.3,17.2))
            rect(9.3,7.1,8.5,5.8,1)
        case .callout:
            d.stroke.move(to: pt(5.2,3.4)); d.stroke.addLine(to: pt(14.8,3.4))
            d.stroke.addQuadCurve(to: pt(17,5.6), control: pt(17,3.4))
            d.stroke.addLine(to: pt(17,11.8)); d.stroke.addQuadCurve(to: pt(14.8,14), control: pt(17,14))
            line([14.8,14,9.6,14,5.5,17.1,5.5,14,5.2,14])
            d.stroke.addQuadCurve(to: pt(3,11.8), control: pt(3,14))
            d.stroke.addLine(to: pt(3,5.6)); d.stroke.addQuadCurve(to: pt(5.2,3.4), control: pt(3,3.4))
            line([6.5,7.4,13.5,7.4]); line([6.5,10.4,11.2,10.4])
        case .insert:
            plus(10,10,7.2)
        case .plusSquare:
            rect(2.8,2.8,14.4,14.4,2.7); plus(10,10,4)
        case .flag:
            line([4.4,18,4.4,2.4,16.2,2.4,13.4,6.8,16.2,11.2,4.4,11.2])
        case .undo, .redo:
            let mirror = name == .redo
            func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(mirror ? 20-x : x,y) }
            d.stroke.move(to: q(7.2,3.7)); d.stroke.addLine(to: q(2.8,8.2)); d.stroke.addLine(to: q(7.2,12.7))
            d.stroke.move(to: q(2.8,8.2)); d.stroke.addLine(to: q(12.2,8.2))
            d.stroke.addCurve(to: q(12.2,16.8), control1: q(18.6,8.2), control2: q(18.6,16.8))
        case .more:
            dot(4,10,1.3); dot(10,10,1.3); dot(16,10,1.3)
        case .outline:
            rect(2.6,3.5,14.8,13,1.6)
            line([6.2,6.9,13.8,6.9]); line([5.5,10,14.5,10]); line([7.3,13.1,12.7,13.1])
        case .list, .listIndent:
            for y in [CGFloat(4.2), 10, 15.8] {
                let x: CGFloat = name == .listIndent && y != 4.2 ? 6.2 : 3.3
                dot(x,y); line([x+3.6,y,17.5,y])
            }
        case .tasks, .calendar, .calendarAdd:
            rect(3,4.2,14,13.5,2); line([3,8,17,8]); line([6.5,2.5,6.5,5.8]); line([13.5,2.5,13.5,5.8])
            if name == .tasks { line([6.5,12.4,9,14.8,13.6,10.4]) }
            else if name == .calendarAdd { plus(10,12.8,2.6) }
            else { dot(6.6,11.5,0.7); dot(10,11.5,0.7); dot(13.4,11.5,0.7); dot(6.6,14.5,0.7); dot(10,14.5,0.7) }
        case .pitch:
            rect(2.6,3.3,14.8,11.4,1.6); line([6.4,17,13.6,17])
            d.fill.move(to: pt(8.2,6))
            d.fill.addLine(to: pt(12.7,9)); d.fill.addLine(to: pt(8.2,12))
            d.fill.closeSubpath()
        case .zen:
            d.stroke.move(to: pt(7.1,3.2)); d.stroke.addLine(to: pt(4.6,3.2))
            d.stroke.addQuadCurve(to: pt(3.2,4.6), control: pt(3.2,3.2)); d.stroke.addLine(to: pt(3.2,7.1))
            d.stroke.move(to: pt(12.9,3.2)); d.stroke.addLine(to: pt(15.4,3.2))
            d.stroke.addQuadCurve(to: pt(16.8,4.6), control: pt(16.8,3.2)); d.stroke.addLine(to: pt(16.8,7.1))
            d.stroke.move(to: pt(3.2,12.9)); d.stroke.addLine(to: pt(3.2,15.4))
            d.stroke.addQuadCurve(to: pt(4.6,16.8), control: pt(3.2,16.8)); d.stroke.addLine(to: pt(7.1,16.8))
            d.stroke.move(to: pt(16.8,12.9)); d.stroke.addLine(to: pt(16.8,15.4))
            d.stroke.addQuadCurve(to: pt(15.4,16.8), control: pt(16.8,16.8)); d.stroke.addLine(to: pt(12.9,16.8))
        case .search, .zoomIn, .zoomOut:
            circle(8.6,8.6,5.4); line([12.5,12.5,17.6,17.6])
            if name == .zoomIn { plus(8.6,8.6,2.5) }
            if name == .zoomOut { line([6.1,8.6,11.1,8.6]) }
        case .format, .sidebar:
            rect(2.5,3.2,15,13.6,1.6); line([12.2,3.2,12.2,16.8])
            line([14.4,6.8,15.4,6.8]); line([14.4,9.5,15.4,9.5])
        case .focus:
            circle(10,10,5.7); circle(10,10,1.6)
            line([10,1.7,10,4.3]); line([10,15.7,10,18.3]); line([1.7,10,4.3,10]); line([15.7,10,18.3,10])
        case .minimap:
            rect(2.1,3.3,15.8,13.4,1.8); rect(9.8,9.7,5.2,4.2,0.9); line([5.2,6.3,8.1,6.3,8.1,11.8,5.2,11.8])
        case .fit:
            line([7,2.8,2.8,2.8,2.8,7]); line([13,2.8,17.2,2.8,17.2,7])
            line([2.8,13,2.8,17.2,7,17.2]); line([17.2,13,17.2,17.2,13,17.2])
        case .minus: line([4,10,16,10])
        case .plus: plus(10,10,6)
        case .chevronDown: line([5.3,7.4,10,12.1,14.7,7.4])
        case .chevronUp: line([5.3,12.6,10,7.9,14.7,12.6])
        case .chevronLeft: line([12.6,5.3,7.9,10,12.6,14.7])
        case .chevronRight: line([7.4,5.3,12.1,10,7.4,14.7])
        case .sheets, .duplicate, .copy:
            rect(5.3,2.5,11.8,12.8,1.6); line([2.9,5.5,2.9,17.6,14,17.6])
            if name == .sheets { line([8,6.4,14,6.4]); line([8,9.8,12,9.8]) }
        case .close: cross()
        case .check: check()
        case .checkCircle: circle(10,10,7.1); check()
        case .closeCircle: circle(10,10,7.1); cross(10,10,3.2)
        case .link:
            d.stroke.move(to: pt(8.2,11.8)); d.stroke.addCurve(to: pt(8.2,7.5), control1: pt(7,10.5), control2: pt(7,8.8))
            d.stroke.addLine(to: pt(12.8,2.9)); d.stroke.addCurve(to: pt(17.1,7.2), control1: pt(15.7,0), control2: pt(20,4.3))
            d.stroke.addLine(to: pt(14.8,9.5))
            d.stroke.move(to: pt(11.8,8.2)); d.stroke.addCurve(to: pt(11.8,12.5), control1: pt(13,9.5), control2: pt(13,11.2))
            d.stroke.addLine(to: pt(7.2,17.1)); d.stroke.addCurve(to: pt(2.9,12.8), control1: pt(4.3,20), control2: pt(0,15.7))
            d.stroke.addLine(to: pt(5.2,10.5))
        case .notes:
            rect(3.6,2.6,12.8,14.8,1.9); line([6.7,6.5,13.3,6.5]); line([6.7,10,13.3,10]); line([6.7,13.5,10.8,13.5])
        case .image:
            rect(2.5,3.1,15,13.8,2); circle(7,7.1,1.4)
            line([3.3,14.9,8.2,10.3,11.1,13,14.3,9.8,17,12.5])
        case .equation:
            line([16.1,3.3,6.1,3.3,11.6,10,6.1,16.7,16.1,16.7])
        case .settings:
            for (y,x) in [(CGFloat(4.7),CGFloat(6.5)),(10,13.5),(15.3,8.2)] {
                line([2.5,y,x-2,y]); line([x+2,y,17.5,y]); circle(x,y,2)
            }
        case .palette:
            d.stroke.move(to: pt(10,2.5))
            d.stroke.addCurve(to: pt(17.5,9.9), control1: pt(14.6,2.5), control2: pt(17.5,5.5))
            d.stroke.addCurve(to: pt(12.9,12.6), control1: pt(17.5,13.1), control2: pt(15.4,13.2))
            d.stroke.addCurve(to: pt(10.4,16.8), control1: pt(10.5,12), control2: pt(9,13.8))
            d.stroke.addCurve(to: pt(2.5,10), control1: pt(8.6,19.3), control2: pt(2.5,15.8))
            d.stroke.addCurve(to: pt(10,2.5), control1: pt(2.5,5.8), control2: pt(5.5,2.5))
            dot(6.2,7,1); dot(10.2,5.4,1); dot(14.1,7.7,1); dot(5.7,11.5,1)
        case .timer:
            circle(10,11.2,6.2); line([10,5,10,2]); line([7.5,2,12.5,2]); line([10,7.6,10,11.2,12.6,12.6]); line([14.8,6.3,16.2,4.9])
        case .play: line([6.6,3.8,15.8,10,6.6,16.2],closed:true)
        case .pause: line([7.3,4.3,7.3,15.7]); line([12.7,4.3,12.7,15.7])
        case .reset:
            d.stroke.move(to: pt(4,5.2))
            d.stroke.addCurve(to: pt(14.7,4.6), control1: pt(7.6,1.1), control2: pt(12.3,1.7))
            d.stroke.addCurve(to: pt(14.7,15.4), control1: pt(18,8), control2: pt(18,12))
            d.stroke.addCurve(to: pt(3.5,12.8), control1: pt(11.2,19.3), control2: pt(5.6,17.2))
            line([4,2.4,4,6.4,8,6.4])
        case .edit:
            line([3.4,13.3,13.8,2.9,17.1,6.2,6.7,16.6,2.7,17.3],closed:true)
            line([11.7,5,15,8.3]); line([3.4,13.3,6.7,16.6])
        case .collapse, .expand, .sort:
            if name != .expand { line([5.3,7.9,10,3.2,14.7,7.9]) }
            else { line([5.3,3.2,10,7.9,14.7,3.2]) }
            if name == .collapse { line([5.3,16.8,10,12.1,14.7,16.8]) }
            else { line([5.3,12.1,10,16.8,14.7,12.1]) }
        case .warning:
            d.stroke.move(to: pt(8.8,3))
            d.stroke.addQuadCurve(to: pt(11.2,3), control: pt(10,0.9))
            d.stroke.addLine(to: pt(17.7,15.3))
            d.stroke.addQuadCurve(to: pt(16.5,17.2), control: pt(18.7,17.2))
            d.stroke.addLine(to: pt(3.5,17.2)); d.stroke.addQuadCurve(to: pt(2.3,15.3), control: pt(1.3,17.2))
            d.stroke.closeSubpath(); line([10,6.7,10,11.9]); dot(10,14.4,0.8)
        case .info, .help:
            circle(10,10,7.4)
            if name == .info { dot(10,5.8); line([10,9,10,14.3]) }
            else {
                curve(7.5,7.3,7.5,4,13.5,4,12.7,7.4)
                curve(12.7,7.4,12.5,9.1,10,9.4,10,11.8); dot(10,14.4,0.8)
            }
        case .eye, .eyeOff:
            d.stroke.move(to: pt(2,10))
            d.stroke.addQuadCurve(to: pt(10,4.6), control: pt(5.5,4.6))
            d.stroke.addQuadCurve(to: pt(18,10), control: pt(14.5,4.6))
            d.stroke.addQuadCurve(to: pt(10,15.4), control: pt(14.5,15.4))
            d.stroke.addQuadCurve(to: pt(2,10), control: pt(5.5,15.4)); d.stroke.closeSubpath()
            circle(10,10,2.4)
            if name == .eyeOff { line([3.4,3.4,16.6,16.6]) }
        case .lock:
            rect(4.1,8.3,11.8,8.8,2)
            d.stroke.move(to: pt(6.8,8.3)); d.stroke.addLine(to: pt(6.8,5.8))
            d.stroke.addCurve(to: pt(13.2,5.8), control1: pt(6.8,1.7), control2: pt(13.2,1.7))
            d.stroke.addLine(to: pt(13.2,8.3)); dot(10,12.1,0.9); line([10,12.1,10,14.1])
        case .export:
            line([5.8,8.6,3.8,8.6,3.8,17.2,16.2,17.2,16.2,8.6,14.2,8.6])
            line([10,12.2,10,2.3,6.4,5.9]); line([10,2.3,13.6,5.9])
        case .folder:
            line([2.4,5.7,2.4,3.9,8,3.9,10,6,17.6,6,17.6,16.3,2.4,16.3],closed:true)
        case .checkbox:
            rect(3,3,14,14,2.4); check()
        case .arrowRight, .arrowLeft, .arrowUp, .arrowDown: arrow(name)
        case .alignLeft, .alignCenter, .alignRight, .alignJustify:
            for (i,y) in [CGFloat(4.5),8.2,11.8,15.5].enumerated() {
                let width: CGFloat = i.isMultiple(of: 2) || name == .alignJustify ? 13 : 8.5
                let left: CGFloat = name == .alignCenter ? (20-width)/2 : name == .alignRight ? 16.5-width : 3.5
                line([left,y,left+width,y])
            }
        case .bold:
            line([6,3.6,6,16.4])
            curve(6,3.6,18.5,2.1,18.5,10,6,9.8)
            curve(6,9.8,19.5,8.2,19.5,17.9,6,16.4)
        case .italic:
            line([9.1,3.7,15.7,3.7]); line([13.1,3.7,7,16.3]); line([4.3,16.3,10.9,16.3])
        case .underline:
            d.stroke.move(to: pt(5.1,3.2)); d.stroke.addLine(to: pt(5.1,10))
            d.stroke.addCurve(to: pt(14.9,10), control1: pt(5.1,15.5), control2: pt(14.9,15.5))
            d.stroke.addLine(to: pt(14.9,3.2)); line([4.1,17,15.9,17])
        case .strike:
            curve(14.6,5.3,11.4,1.9,5.7,3.3,6.2,6.8)
            curve(6.2,6.8,6.7,10.9,14.3,8.8,14,13.1)
            curve(14,13.1,13.7,17.4,6.6,17.7,5.1,14.1)
            line([3.2,10,16.8,10])
        case .person:
            circle(10,5.7,3)
            d.stroke.move(to: pt(3.4,17)); d.stroke.addCurve(to: pt(16.6,17), control1: pt(3.4,9.5), control2: pt(16.6,9.5))
            d.stroke.closeSubpath()
        case .trash:
            line([3.2,5.2,16.8,5.2]); line([7.2,5.2,7.2,2.7,12.8,2.7,12.8,5.2])
            line([4.8,5.2,5.6,17.3,14.4,17.3,15.2,5.2]); line([8,8.4,8,14]); line([12,8.4,12,14])
        case .heart:
            d.stroke.move(to: pt(10,16.8))
            d.stroke.addCurve(to: pt(3.1,6), control1: pt(2,11.7), control2: pt(0.6,8.9))
            d.stroke.addCurve(to: pt(10,6), control1: pt(5.1,2.4), control2: pt(8,3.2))
            d.stroke.addCurve(to: pt(16.9,6), control1: pt(12,3.2), control2: pt(14.9,2.4))
            d.stroke.addCurve(to: pt(10,16.8), control1: pt(19.4,8.9), control2: pt(18,11.7))
            d.stroke.closeSubpath()
        case .marker:
            circle(10,10,7.2); dot(7.4,8,0.75); dot(12.6,8,0.75)
            curve(6.8,11.3,8,14.2,12,14.2,13.2,11.3)
        case .star:
            for i in 0..<10 {
                let a = CGFloat(i) * .pi / 5 - .pi / 2
                let r: CGFloat = i.isMultiple(of: 2) ? 7.8 : 3.6
                let p = pt(10+cos(a)*r,10+sin(a)*r)
                if i == 0 { d.stroke.move(to:p) } else { d.stroke.addLine(to:p) }
            }
            d.stroke.closeSubpath()
        case .filter:
            line([3,4,17,4,11.8,10,11.8,15.6,8.2,17,8.2,10],closed:true)
        case .drive:
            rect(2.8,4.2,14.4,11.6,2); line([2.8,11.4,17.2,11.4]); dot(14.1,13.6,0.9); dot(10.8,13.6,0.9)
        case .cut:
            circle(5.3,14.2,2.8); circle(14.7,14.2,2.8)
            line([7.2,12.2,16.5,2.8]); line([12.8,12.2,3.5,2.8]); dot(10,9.4,0.6)
        case .paste:
            rect(4,4.5,12,13,1.7); rect(7,2.5,6,4,1.2); line([7,10,13,10]); line([7,13.6,11.5,13.6])
        case .globe:
            circle(10,10,7.2); line([2.8,10,17.2,10])
            d.stroke.addEllipse(in: CGRect(x:6.4,y:2.8,width:7.2,height:14.4))
        case .inbox:
            line([2.5,11,5.2,3.7,14.8,3.7,17.5,11,17.5,16.3,2.5,16.3],closed:true)
            line([2.5,11,6.5,11,8,13.5,12,13.5,13.5,11,17.5,11])
        case .color:
            d.stroke.move(to: pt(10,2.6))
            d.stroke.addCurve(to: pt(15.4,12), control1: pt(12.1,6.2), control2: pt(15.4,9.2))
            d.stroke.addCurve(to: pt(4.6,12), control1: pt(15.4,19.5), control2: pt(4.6,19.5))
            d.stroke.addCurve(to: pt(10,2.6), control1: pt(4.6,9.2), control2: pt(7.9,6.2))
            d.stroke.closeSubpath()
        case .line: line([3,17,17,3])
        case .shape: rect(3.2,4.7,13.6,10.6,2.5)
        case .text: line([3.5,4.2,16.5,4.2]); line([10,4.2,10,16]); line([6.8,16,13.2,16])
        case .pin:
            line([6.5,3.5,13.5,3.5,12.3,8.3,15.6,11.5,4.4,11.5,7.7,8.3],closed:true); line([10,11.5,10,17.7])
        case .save:
            line([5.8,8.6,3.8,8.6,3.8,17.2,16.2,17.2,16.2,8.6,14.2,8.6])
            line([10,2.3,10,12.2,6.4,8.6]); line([10,12.2,13.6,8.6])
        case .documentAdd:
            line([4.5,2.2,11.7,2.2,15.8,6.3,15.8,12.2]); line([11.7,2.2,11.7,6.3,15.8,6.3])
            line([4.5,2.2,4.5,17.8,10.4,17.8]); line([7.4,9.4,11.5,9.4])
            plus(14.6,15.3,2.8)
        case .tag:
            line([3,3.3,10.1,3.3,17,10.2,10,17.3,3,10.3],closed:true); circle(6.5,6.8,1.1)
        case .timeline:
            line([3.2,3.3,3.2,16.7,17,16.7])
            line([6.7,7.4,12.7,7.4]); line([9.2,10.8,16,10.8]); line([12.5,14,16,14])
        case .numberedList:
            line([3.1,3.3,4.3,2.6,4.3,6.3]); line([3.2,6.3,5.5,6.3])
            curve(3,9.3,3,7.7,5.6,7.7,5.6,9.1); line([5.6,9.1,3,12,5.7,12])
            curve(3,14.3,6,12.8,6,16.3,4,15.7); curve(4,15.7,6.4,15.5,5.7,18.2,3,17)
            line([8.5,4.6,17,4.6]); line([8.5,10.1,17,10.1]); line([8.5,15.6,17,15.6])
        case .tree:
            circle(10,3.8,1.8); circle(4.2,15.9,1.8); circle(15.8,15.9,1.8)
            line([10,5.6,10,10.3,4.2,10.3,4.2,14.1]); line([10,10.3,15.8,10.3,15.8,14.1])
        case .bulb:
            d.stroke.move(to: pt(7,14.4)); d.stroke.addLine(to: pt(7,12.8))
            d.stroke.addCurve(to: pt(10,2.5), control1: pt(0.5,8.8), control2: pt(5.4,2.5))
            d.stroke.addCurve(to: pt(13,12.8), control1: pt(14.6,2.5), control2: pt(19.5,8.8))
            d.stroke.addLine(to: pt(13,14.4)); d.stroke.closeSubpath()
            line([7.8,16.5,12.2,16.5]); line([9,18.1,11,18.1])
        case .package:
            line([10,2.2,17.4,6,17.4,14,10,17.8,2.6,14,2.6,6],closed:true)
            line([2.6,6,10,9.8,17.4,6]); line([10,9.8,10,17.8]); line([6.3,4.1,13.6,7.9,13.6,11])
        case .target:
            circle(10,10,7.4); circle(10,10,4.6); circle(10,10,1.4)
        case .book:
            d.stroke.move(to: pt(10,5.2)); d.stroke.addQuadCurve(to: pt(2.5,3.7), control: pt(6.4,2.2))
            d.stroke.addLine(to: pt(2.5,15.7)); d.stroke.addQuadCurve(to: pt(10,17.1), control: pt(6.7,14.2))
            d.stroke.addQuadCurve(to: pt(17.5,15.7), control: pt(13.3,14.2))
            d.stroke.addLine(to: pt(17.5,3.7)); d.stroke.addQuadCurve(to: pt(10,5.2), control: pt(13.6,2.2))
            line([10,5.2,10,17.1])
        case .gears:
            let center = pt(10,10)
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                let inner: CGFloat = 6.4, outer: CGFloat = 8.4
                line([center.x+cos(a)*inner,center.y+sin(a)*inner,
                      center.x+cos(a)*outer,center.y+sin(a)*outer])
            }
            circle(10,10,6.4); circle(10,10,2.5)
        case .team:
            circle(10,5.7,2.7); circle(4.5,7.3,1.7); circle(15.5,7.3,1.7)
            d.stroke.move(to: pt(5.4,17))
            d.stroke.addCurve(to: pt(14.6,17), control1: pt(5.4,10), control2: pt(14.6,10))
            d.stroke.closeSubpath()
            curve(2.1,15.3,2.1,12,4.6,10.8,6,12); curve(14,12,15.4,10.8,17.9,12,17.9,15.3)
        case .clock:
            circle(10,10,7.3); line([10,5.6,10,10,13.5,11.9])
        case .dot: dot(10,10,3)
        case .circle: circle(10,10,6.8)
        case .progress:
            circle(10,10,7.1)
            d.fill.move(to: pt(10,3.7)); d.fill.addArc(center: pt(10,10), radius: 6.3,
                startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            d.fill.closeSubpath()
        case .diamond: line([10,2.8,17.2,10,10,17.2,2.8,10],closed:true)
        case .floatingTopic:
            line([2.8,7,2.8,5,5,5]); line([8.3,5,11.7,5]); line([15,5,17.2,5,17.2,7])
            line([2.8,13,2.8,15,5,15]); line([8.3,15,11.7,15]); line([15,15,17.2,15,17.2,13])
            line([6.2,10,13.8,10]); line([2.8,9.5,2.8,10.5]); line([17.2,9.5,17.2,10.5])
        case .brush:
            line([8.4,11.1,14.1,3.7,16.3,5.9,9,11.7],closed:true)
            d.stroke.move(to: pt(8.4,11.1)); d.stroke.addCurve(to: pt(3,16.9), control1: pt(4.5,8.9), control2: pt(6.3,15.3))
            d.stroke.addCurve(to: pt(9,11.7), control1: pt(9,17.5), control2: pt(11.2,14))
        case .sticker:
            d.stroke.move(to: pt(5.5,3)); d.stroke.addLine(to: pt(14.5,3))
            d.stroke.addQuadCurve(to: pt(17,5.5), control: pt(17,3))
            d.stroke.addLine(to: pt(17,11.5)); d.stroke.addLine(to: pt(11.5,17))
            d.stroke.addLine(to: pt(5.5,17)); d.stroke.addQuadCurve(to: pt(3,14.5), control: pt(3,17))
            d.stroke.addLine(to: pt(3,5.5)); d.stroke.addQuadCurve(to: pt(5.5,3), control: pt(3,3))
            d.stroke.move(to: pt(11.5,17)); d.stroke.addLine(to: pt(11.5,12.5))
            d.stroke.addQuadCurve(to: pt(12.5,11.5), control: pt(11.5,11.5)); d.stroke.addLine(to: pt(17,11.5))
            dot(7.5,7.8,0.85); dot(12.2,7.8,0.85)
            curve(7.2,10.8,8.5,12.6,10.8,12.4,11.6,10.8)
        case .label:
            line([2.8,10,7.2,4.6,16.8,4.6,16.8,15.4,7.2,15.4],closed:true)
            circle(7.6,10,1.2)
        case .hyperlink:
            d.stroke.move(to: pt(8.2,11.8)); d.stroke.addCurve(to: pt(8.2,7.5), control1: pt(7,10.5), control2: pt(7,8.8))
            d.stroke.addLine(to: pt(12.8,2.9)); d.stroke.addCurve(to: pt(17.1,7.2), control1: pt(15.7,0), control2: pt(20,4.3))
            d.stroke.addLine(to: pt(14.8,9.5))
            d.stroke.move(to: pt(11.8,8.2)); d.stroke.addCurve(to: pt(11.8,12.5), control1: pt(13,9.5), control2: pt(13,11.2))
            d.stroke.addLine(to: pt(7.2,17.1)); d.stroke.addCurve(to: pt(2.9,12.8), control1: pt(4.3,20), control2: pt(0,15.7))
            d.stroke.addLine(to: pt(5.2,10.5))
        case .copyStyle:
            rect(3,3.2,9.2,4.4,1.2)
            line([12.2,5.4,14.8,5.4,14.8,9.2,9,9.2,9,11.6])
            rect(7.3,11.6,3.4,5.4,1)
            plus(15.2,14.6,2.2)
        case .pasteStyle:
            rect(3,3.2,9.2,4.4,1.2)
            line([12.2,5.4,14.8,5.4,14.8,9.2,9,9.2,9,11.6])
            rect(7.3,11.6,3.4,5.4,1)
            line([13.2,14.5,14.8,16.2,17.6,12.8])
        case .gridView:
            rect(2.6,2.6,6,6,1.4); rect(11.4,2.6,6,6,1.4)
            rect(2.6,11.4,6,6,1.4); rect(11.4,11.4,6,6,1.4)
        case .listView:
            rect(2.8,3.6,3.2,2.8,0.8); line([8.4,5,17.2,5])
            rect(2.8,8.6,3.2,2.8,0.8); line([8.4,10,17.2,10])
            rect(2.8,13.6,3.2,2.8,0.8); line([8.4,15,17.2,15])
        case .today:
            rect(3,4.2,14,13.5,2); line([3,8.2,17,8.2]); line([6.5,2.5,6.5,5.8]); line([13.5,2.5,13.5,5.8])
            dot(10,12.8,2.1)
        case .presenter:
            rect(2.5,3,11,8.5,1.4); rect(6.5,8.5,11,8.5,1.4)
            line([9,12,15,12]); line([9,14.5,13.2,14.5])
        case .pomodoro:
            circle(10,11.4,6.1)
            curve(10,5.3,10,3.2,12.4,2.6,13.6,3.4)
            line([7.6,4.2,10,5.3,12.4,4.2])
            line([10,8.2,10,11.4,12.5,12.7])
        case .print:
            line([5.5,7.2,5.5,3,14.5,3,14.5,7.2])
            rect(2.8,7.2,14.4,6.4,1.6)
            rect(5.5,11.4,9,5.8,1)
            dot(14.4,9.6,0.8)
        case .importFile:
            line([4.5,2.4,11.8,2.4,15.8,6.4,15.8,17.6,4.5,17.6,4.5,13.8])
            line([11.8,2.4,11.8,6.4,15.8,6.4])
            line([2.4,10,11.2,10]); line([8.4,7.2,11.2,10,8.4,12.8])
        case .mindMap:
            rect(7,7.6,6,4.8,1.4)
            curve(7,10,5.2,10,4.8,5.6,3,5.6); dot(2.8,5.6,1.2)
            curve(7,10,5.2,10,4.8,14.4,3,14.4); dot(2.8,14.4,1.2)
            curve(13,10,14.8,10,15.2,5.6,17,5.6); dot(17.2,5.6,1.2)
            curve(13,10,14.8,10,15.2,14.4,17,14.4); dot(17.2,14.4,1.2)
        case .code:
            line([6.8,6.2,2.8,10,6.8,13.8])
            line([13.2,6.2,17.2,10,13.2,13.8])
            line([11.4,4.2,8.6,15.8])
        case .copyImage:
            rect(5.2,2.8,12.2,11.6,1.8)
            circle(9.0,6.4,1.15)
            line([6.0,12.8,9.6,9.4,12.0,11.4,14.6,8.8,16.8,11.0])
            line([2.8,6.2,2.8,17.2,13.8,17.2])
        }
        return d
    }
}
