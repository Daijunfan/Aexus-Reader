import AppKit
import CoreGraphics

/// Native counterpart of MindMapUI.MarkerGlyph. This target deliberately has no
/// MindMapUI dependency. Keep the exact ID table and 20-point artwork synchronized
/// with MarkerGlyphs.swift; arbitrary archive identifiers remain custom tags.
@MainActor
enum CanvasMarkerArtwork {
    static func draw(_ identifier: String, in rect: CGRect, context: CGContext) {
        guard !rect.isNull, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width, rect.height) / 20
        let origin = CGPoint(x: rect.midX - 10 * scale, y: rect.midY - 10 * scale)
        guard scale.isFinite, scale > 0, origin.x.isFinite, origin.y.isFinite else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineDash(phase: 0, lengths: [])
        artwork(for: canonical(identifier), in: context).draw(in: context)
    }

    /// Cache normalized vector commands, never a bitmap or a drawing context.
    /// There are 53 built-in keys and one shared custom-tag entry, so imported
    /// marker names, zoom levels and display scales cannot grow the cache.
    private static var artworkCache: [String: Artwork] = [:]
    private static let customArtworkKey = ""

    private enum Command {
        case fill(CGPath, CGColor)
        case stroke(CGPath, CGColor, CGFloat)
        case gradient(CGPath, CGGradient, CGPoint, CGPoint)
        case label(NSAttributedString, CGPoint)
        case save
        case restore
        case translate(CGFloat, CGFloat)
        case rotate(CGFloat)
    }

    @MainActor
    private final class Recorder {
        var commands: [Command] = []
    }

    @MainActor
    private struct Artwork {
        let commands: [Command]

        func draw(in context: CGContext) {
            for command in commands {
                switch command {
                case let .fill(path, ink):
                    context.setFillColor(ink)
                    context.addPath(path)
                    context.fillPath()
                case let .stroke(path, ink, width):
                    context.setStrokeColor(ink)
                    context.setLineWidth(width)
                    context.addPath(path)
                    context.strokePath()
                case let .gradient(path, gradient, start, end):
                    context.saveGState()
                    context.addPath(path)
                    context.clip()
                    context.drawLinearGradient(gradient, start: start, end: end, options: [])
                    context.restoreGState()
                case let .label(text, origin):
                    drawLabel(text, at: origin, in: context)
                case .save:
                    context.saveGState()
                case .restore:
                    context.restoreGState()
                case let .translate(x, y):
                    context.translateBy(x: x, y: y)
                case let .rotate(angle):
                    context.rotate(by: angle)
                }
            }
        }

        private func drawLabel(_ text: NSAttributedString, at origin: CGPoint, in context: CGContext) {
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            defer { NSGraphicsContext.current = previous }
            text.draw(at: origin)
        }
    }

    private static func artwork(for key: String, in context: CGContext) -> Artwork {
        if let cached = artworkCache[key] { return cached }
        // Preserve the original flipped AppKit measurement environment for the
        // first label, while retaining only immutable label data afterward.
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }
        let recorder = Recorder()
        paint(key, recorder)
        let result = Artwork(commands: recorder.commands)
        artworkCache[key] = result
        return result
    }

    private static let priorities: [String: Int] = Dictionary(
        uniqueKeysWithValues: (1...9).map { ("priority-\($0)", $0) }
    )
    private static let progress: [String: CGFloat] = [
        "task-start": 0, "task-1oct": 0.125, "task-quarter": 0.25,
        "task-3oct": 0.375, "task-half": 0.5, "task-5oct": 0.625,
        "task-3quar": 0.75, "task-7oct": 0.875, "task-done": 1
    ]
    private static let flags: Set<String> = [
        "flag-red", "flag-orange", "flag-yellow", "flag-green", "flag-blue", "flag-purple"
    ]
    private static let stars: Set<String> = [
        "star", "star-red", "star-blue", "star-green", "star-purple"
    ]
    private static let arrows: [String: CGFloat] = [
        "arrow-right": 0, "arrow-up": -90, "arrow-down": 90,
        "arrow-left": 180, "arrow-up-right": -45, "arrow-down-right": 45
    ]
    private static let faces: Set<String> = [
        "smiley-smile", "smiley-laugh", "smiley-neutral",
        "smiley-sad", "smiley-angry", "smiley-surprise"
    ]
    private static let otherIDs: Set<String> = [
        "symbol-check", "symbol-cross", "symbol-question", "symbol-warning",
        "symbol-info", "important", "idea", "people", "heart", "clock", "lock", "lightning"
    ]
    private static let aliases: [String: String] = [
        "star-yellow": "star", "smiley": "smiley-smile", "question": "symbol-question",
        "warning": "symbol-warning", "task-3quarter": "task-3quar",
        "task-three-quarter": "task-3quar", "task-0": "task-start",
        "task-1": "task-quarter", "task-2": "task-half", "task-3": "task-3quar",
        "task-4": "task-done", "task-complete": "task-done", "task-completed": "task-done",
        "task-1eighth": "task-1oct", "task-3eighth": "task-3oct",
        "task-5eighth": "task-5oct", "task-7eighth": "task-7oct",
        "symbol-right": "symbol-check", "symbol-wrong": "symbol-cross"
    ]

    private static func canonical(_ identifier: String) -> String {
        let lower = identifier.lowercased()
        if let alias = aliases[lower] { return alias }
        if priorities[lower] != nil || progress[lower] != nil || flags.contains(lower) ||
            stars.contains(lower) || arrows[lower] != nil || faces.contains(lower) ||
            otherIDs.contains(lower) {
            return lower
        }
        return customArtworkKey
    }

    private static func color(_ rgb: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    private static func path(_ body: (CGMutablePath) -> Void) -> CGPath {
        let result = CGMutablePath()
        body(result)
        return result
    }
    private static func circle(_ x: CGFloat, _ y: CGFloat, _ diameter: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter), transform: nil)
    }
    private static func points(_ values: [(CGFloat, CGFloat)], close: Bool = false) -> CGPath {
        path { p in
            guard let first = values.first else { return }
            p.move(to: pt(first.0, first.1))
            for value in values.dropFirst() { p.addLine(to: pt(value.0, value.1)) }
            if close { p.closeSubpath() }
        }
    }
    private static func fill(_ path: CGPath, _ context: Recorder, _ ink: NSColor) {
        context.commands.append(.fill(path, ink.cgColor))
    }
    private static func line(_ path: CGPath, _ context: Recorder, _ ink: NSColor,
                             _ width: CGFloat = 1.45) {
        context.commands.append(.stroke(path, ink.cgColor, width))
    }
    private static func label(_ value: String, _ context: Recorder, ink: NSColor,
                              size: CGFloat = 11.4) {
        let text = NSAttributedString(string: value, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: ink
        ])
        let measured = text.size()
        context.commands.append(.label(text, pt(10 - measured.width / 2, 10 - measured.height / 2)))
    }
    private static func hue(_ identifier: String) -> NSColor {
        switch identifier.split(separator: "-").last {
        case "red": color(0xE94E50)
        case "orange": color(0xF38B39)
        case "yellow": color(0xF5BE3C)
        case "green": color(0x42B77A)
        case "blue": color(0x4C91EA)
        case "purple": color(0x9C72DF)
        default: color(0xF5BE3C)
        }
    }
    private static func star() -> CGPath {
        let vertices = (0..<10).map { index -> CGPoint in
            let angle = CGFloat(index) * .pi / 5 - .pi / 2
            let radius: CGFloat = index.isMultiple(of: 2) ? 5.6 : 2.55
            return pt(10 + cos(angle) * radius, 10 + sin(angle) * radius)
        }
        func mix(_ a: CGPoint, _ b: CGPoint, _ fraction: CGFloat) -> CGPoint {
            pt(a.x + (b.x - a.x) * fraction, a.y + (b.y - a.y) * fraction)
        }
        return path { p in
            for index in vertices.indices {
                let vertex = vertices[index]
                let prior = vertices[(index + 9) % 10]
                let next = vertices[(index + 1) % 10]
                let start = mix(vertex, prior, 0.11), end = mix(vertex, next, 0.11)
                if index == 0 { p.move(to: start) } else { p.addLine(to: start) }
                p.addQuadCurve(to: end, control: vertex)
            }
            p.closeSubpath()
        }
    }

    private static func paint(_ key: String, _ context: Recorder) {
        let white = NSColor.white
        let brown = color(0x493A20)
        let blue = color(0x4594E8)
        let green = color(0x46B780)
        let disc = circle(1.8, 1.8, 16.4)
        if let number = priorities[key] {
            // Flat discs and white numerals match the current Marker panel.
            // Keep this table synchronized with MindMapUI.MarkerGlyphs.swift.
            let tones: [UInt32] = [
                0xE94E50, 0xF38B39, 0xF5BE3C, 0x42B77A, 0x4C91EA,
                0x9C72DF, 0x8B95A5, 0x728094, 0x728094
            ]
            fill(disc, context, color(tones[number - 1]))
            label(String(number), context, ink: white, size: 12.1)
            return
        }
        if let fraction = progress[key] {
            if fraction == 1 {
                fill(disc, context, green)
                line(points([(5.8,10.2),(8.6,13),(14.2,7.2)]), context, white, 1.8)
            } else {
                let ring = circle(2.7, 2.7, 14.6)
                fill(ring, context, green.withAlphaComponent(0.06))
                if fraction == 0 {
                    fill(points([(8.2,6.5),(13.1,10),(8.2,13.5)], close: true), context, green)
                } else {
                    fill(path { p in
                        p.move(to: pt(10, 10))
                        p.addArc(center: pt(10, 10), radius: 6.1,
                                 startAngle: -.pi / 2,
                                 endAngle: -.pi / 2 + 2 * .pi * fraction, clockwise: false)
                        p.closeSubpath()
                    }, context, green)
                }
                line(ring, context, green)
            }
            return
        }
        if flags.contains(key) {
            fill(disc, context, hue(key))
            fill(path { p in
                p.move(to: pt(6.4, 5.2))
                p.addQuadCurve(to: pt(10.2, 5.6), control: pt(8.4, 4.6))
                p.addQuadCurve(to: pt(14, 5.2), control: pt(12.2, 6.2))
                p.addLine(to: pt(14, 11.2))
                p.addQuadCurve(to: pt(10.2, 11.6), control: pt(12.2, 12.2))
                p.addQuadCurve(to: pt(6.4, 11.2), control: pt(8.4, 10.6))
                p.closeSubpath()
            }, context, white)
            line(points([(6.1,5),(6.1,15.1)]), context, white, 1.25)
            return
        }
        if stars.contains(key) {
            fill(disc, context, hue(key))
            fill(star(), context, white)
            return
        }
        if let angle = arrows[key] {
            context.commands.append(.save)
            context.commands.append(.translate(10, 10))
            context.commands.append(.rotate(angle * .pi / 180))
            context.commands.append(.translate(-10, -10))
            fill(path { p in
                p.move(to: pt(2.7,8)); p.addLine(to: pt(10.3,8)); p.addLine(to: pt(10.3,4.6))
                p.addQuadCurve(to: pt(11.2,4.2), control: pt(10.3,3.8))
                p.addLine(to: pt(17.2,9.4))
                p.addQuadCurve(to: pt(17.2,10.6), control: pt(18,10))
                p.addLine(to: pt(11.2,15.8))
                p.addQuadCurve(to: pt(10.3,15.4), control: pt(10.3,16.2))
                p.addLine(to: pt(10.3,12)); p.addLine(to: pt(2.7,12)); p.closeSubpath()
            }, context, color(0x4C91EA))
            context.commands.append(.restore)
            return
        }
        if faces.contains(key) {
            fill(disc, context, color(0xF5BE3C))
            let faceInk = color(0x694D22)
            fill(circle(5.5,6.4,1.8), context, faceInk)
            fill(circle(12.7,6.4,1.8), context, faceInk)
            if key == "smiley-angry" {
                line(points([(5.1,5.6),(7.7,6.6)]), context, faceInk, 1.1)
                line(points([(12.3,6.6),(14.9,5.6)]), context, faceInk, 1.1)
            }
            let mouth = path { p in
                switch key {
                case "smiley-sad", "smiley-angry":
                    p.move(to: pt(6.7,13.8))
                    p.addQuadCurve(to: pt(13.3,13.8), control: pt(10,9.5))
                case "smiley-neutral":
                    p.move(to: pt(6.8,12.7)); p.addLine(to: pt(13.2,12.7))
                case "smiley-surprise":
                    p.addEllipse(in: CGRect(x: 8.4, y: 10.4, width: 3.2, height: 4.3))
                case "smiley-laugh":
                    p.move(to: pt(5.7,10.8)); p.addLine(to: pt(14.3,10.8))
                    p.addQuadCurve(to: pt(5.7,10.8), control: pt(10,19))
                    p.closeSubpath()
                default:
                    p.move(to: pt(6.5,11.2))
                    p.addQuadCurve(to: pt(13.5,11.2), control: pt(10,16.4))
                }
            }
            if key == "smiley-laugh" || key == "smiley-surprise" { fill(mouth, context, faceInk) }
            else { line(mouth, context, faceInk, 1.35) }
            return
        }
        switch key {
        case "symbol-check", "symbol-cross":
            fill(disc, context, key == "symbol-check" ? green : color(0xE94E50))
            if key == "symbol-check" {
                line(points([(5.8,10.2),(8.6,13),(14.2,7.2)]), context, white, 1.8)
            } else {
                line(points([(6.8,6.8),(13.2,13.2)]), context, white, 1.8)
                line(points([(13.2,6.8),(6.8,13.2)]), context, white, 1.8)
            }
        case "symbol-question", "symbol-info", "important":
            fill(disc, context, key == "important" ? color(0xE94E50) : blue)
            if key == "symbol-question" { label("?", context, ink: white, size: 12.6) }
            else {
                let info = key == "symbol-info"
                fill(circle(9.1, info ? 4.7 : 13.3, 1.8), context, white)
                line(points([(10, info ? 8.5 : 5.6),(10, info ? 14 : 10.9)]), context, white, 1.7)
            }
        case "symbol-warning":
            fill(path { p in
                p.move(to: pt(8.8,3))
                p.addQuadCurve(to: pt(11.2,3), control: pt(10,0.8))
                p.addLine(to: pt(17.8,14.9))
                p.addQuadCurve(to: pt(16.5,17), control: pt(19,17))
                p.addLine(to: pt(3.5,17))
                p.addQuadCurve(to: pt(2.2,14.9), control: pt(1,17))
                p.closeSubpath()
            }, context, color(0xF5BE3C))
            line(points([(10,6.8),(10,11.3)]), context, brown, 1.65)
            fill(circle(9.1,13.2,1.8), context, brown)
        case "idea":
            fill(path { p in
                p.move(to: pt(7.4,13.7)); p.addLine(to: pt(7.4,12.5))
                p.addQuadCurve(to: pt(4.7,7.3), control: pt(4.7,9.7))
                p.addQuadCurve(to: pt(10,2), control: pt(4.7,2))
                p.addQuadCurve(to: pt(15.3,7.3), control: pt(15.3,2))
                p.addQuadCurve(to: pt(12.6,12.5), control: pt(15.3,9.7))
                p.addLine(to: pt(12.6,13.7)); p.closeSubpath()
            }, context, color(0xF5BE3C))
            line(points([(7.7,15.6),(12.3,15.6)]), context, color(0x718096))
            line(points([(8.7,17.5),(11.3,17.5)]), context, color(0x718096))
        case "people":
            let light = color(0x8FB7EB), dark = color(0x4C91EA)
            fill(circle(11.4,3.8,5), context, light)
            fill(path { p in
                p.move(to: pt(10.5,16.6)); p.addLine(to: pt(17.8,16.6))
                p.addQuadCurve(to: pt(14.2,9.5), control: pt(17.8,9.5))
                p.addQuadCurve(to: pt(10.5,16.6), control: pt(10.5,9.5))
                p.closeSubpath()
            }, context, light)
            fill(circle(4.1,2.9,6.5), context, dark)
            fill(path { p in
                p.move(to: pt(1.8,17)); p.addLine(to: pt(12.9,17))
                p.addQuadCurve(to: pt(7.35,10.1), control: pt(12.9,10.1))
                p.addQuadCurve(to: pt(1.8,17), control: pt(1.8,10.1))
                p.closeSubpath()
            }, context, dark)
        case "heart":
            fill(path { p in
                p.move(to: pt(10,17.3))
                p.addCurve(to: pt(2.5,6.4), control1: pt(4.5,13.1), control2: pt(1.2,10.1))
                p.addCurve(to: pt(10,5.4), control1: pt(4,1.7), control2: pt(8,2))
                p.addCurve(to: pt(17.5,6.4), control1: pt(12,2), control2: pt(16,1.7))
                p.addCurve(to: pt(10,17.3), control1: pt(18.8,10.1), control2: pt(15.5,13.1))
                p.closeSubpath()
            }, context, color(0xE94E50))
        case "clock":
            let ring = circle(2.7,2.7,14.6)
            fill(ring, context, blue.withAlphaComponent(0.08)); line(ring, context, blue)
            line(points([(10,5.8),(10,10),(13.2,11.7)]), context, blue)
        case "lock":
            let lockInk = color(0x718096)
            line(path { p in
                p.move(to: pt(6.1,8.6)); p.addLine(to: pt(6.1,6))
                p.addCurve(to: pt(13.9,6), control1: pt(6.1,0.8), control2: pt(13.9,0.8))
                p.addLine(to: pt(13.9,8.6))
            }, context, lockInk, 1.6)
            fill(CGPath(roundedRect: CGRect(x: 3.7, y: 7.7, width: 12.6, height: 9.7),
                        cornerWidth: 2.2, cornerHeight: 2.2, transform: nil), context, lockInk)
            fill(circle(9,10.7,2), context, white)
            line(points([(10,12.2),(10,14.1)]), context, white, 1.1)
        case "lightning":
            fill(points([(11.6,1.8),(3,11.5),(8.8,11.5),(8.1,18.2),(17,8.4),(11.2,8.4)],
                        close: true), context, color(0xF5BE3C))
        default:
            fill(path { p in
                p.move(to: pt(3,3.2)); p.addLine(to: pt(11.1,3.2)); p.addLine(to: pt(17.4,9.5))
                p.addQuadCurve(to: pt(17.4,11.1), control: pt(18.2,10.3))
                p.addLine(to: pt(11.1,17.4))
                p.addQuadCurve(to: pt(9.6,17.4), control: pt(10.4,18.2))
                p.addLine(to: pt(3,10.8)); p.closeSubpath()
            }, context, color(0x8291A8))
            fill(circle(5,5.2,2.5), context, white)
        }
    }

    /// Human-readable label for a marker identifier (used by the Marker Legend overlay).
    static func displayName(for identifier: String) -> String {
        let key = canonical(identifier)
        if let n = priorities[key] { return "Priority \(n)" }
        switch key {
        case "task-start": return "Task 0%"
        case "task-1oct": return "Task 12%"
        case "task-quarter": return "Task 25%"
        case "task-3oct": return "Task 37%"
        case "task-half": return "Task 50%"
        case "task-5oct": return "Task 62%"
        case "task-3quar": return "Task 75%"
        case "task-7oct": return "Task 87%"
        case "task-done": return "Task Done"
        case "symbol-check": return "Approved"
        case "symbol-cross": return "Rejected"
        case "symbol-question": return "Question"
        case "symbol-exclamation": return "Attention"
        case "symbol-info": return "Info"
        case "symbol-warning": return "Warning"
        case "symbol-plus": return "Add"
        case "symbol-minus": return "Remove"
        case "idea": return "Idea"
        case "people": return "Team"
        case "heart": return "Favorite"
        case "clock": return "Schedule"
        case "lock": return "Locked"
        case "lightning": return "Urgent"
        default:
            return key
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
        }
    }

    // MARK: - Colorful Vector Stickers (24 built-in illustrations in 32×32 vector space, matching StickerCatalog)

    static let allStickerIDs: [String] = [
        // Business
        "sticker-rocket", "sticker-chart", "sticker-target", "sticker-briefcase",
        // Productivity
        "sticker-lightbulb", "sticker-checklist", "sticker-clock", "sticker-bolt",
        // Education
        "sticker-book", "sticker-gradcap", "sticker-atom", "sticker-pencil",
        // Emotions
        "sticker-thumbsup", "sticker-heart", "sticker-fire", "sticker-sparkles",
        // Badges
        "sticker-trophy", "sticker-crown", "sticker-shield", "sticker-megaphone",
        // Arrows
        "sticker-next", "sticker-cycle", "sticker-branch", "sticker-pin"
    ]

    static func drawSticker(_ identifier: String, in rect: CGRect, context: CGContext) {
        StickerArtwork.canvas.draw(identifier, in: rect, context: context)
    }
}

/// The canvas and SwiftUI use the same paths with different badge colors.
package enum StickerArtwork: Sendable {
    case canvas, interfaceLight, interfaceDark

    @MainActor
    package func draw(_ identifier: String, in rect: CGRect, context: CGContext) {
        let darkMode = self == .interfaceDark
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width, rect.height) / 32
        let origin = CGPoint(x: rect.midX - 16 * scale, y: rect.midY - 16 * scale)
        guard scale.isFinite, scale > 0, origin.x.isFinite, origin.y.isFinite else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineDash(phase: 0, lengths: [])

        let key = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func col(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                    green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: alpha).cgColor
        }
        func fillCircle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ hex: Int, _ alpha: CGFloat = 1) {
            context.setFillColor(col(hex, alpha))
            context.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        }
        func fillRoundRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ hex: Int) {
            context.setFillColor(col(hex))
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                                   cornerWidth: r, cornerHeight: r, transform: nil))
            context.fillPath()
        }
        func drawBadgeBase(_ bg: Int, _ border: Int) {
            if darkMode {
                fillCircle(16, 16, 15, border, 0.22)
                context.setStrokeColor(col(border, 0.55))
            } else {
                fillCircle(16, 16, 15, bg)
                context.setStrokeColor(col(border, 0.35))
            }
            context.setLineWidth(1.2)
            context.strokeEllipse(in: CGRect(x: 1.5, y: 1.5, width: 29, height: 29))
        }

        switch key {
        case "sticker-rocket", "rocket":
            drawBadgeBase(0xEEF4FF, 0x3B82F6)
            let body = CGMutablePath()
            body.move(to: CGPoint(x: 16, y: 5))
            body.addQuadCurve(to: CGPoint(x: 21, y: 15), control: CGPoint(x: 21, y: 9))
            body.addLine(to: CGPoint(x: 19.5, y: 22))
            body.addLine(to: CGPoint(x: 12.5, y: 22))
            body.addLine(to: CGPoint(x: 11, y: 15))
            body.addQuadCurve(to: CGPoint(x: 16, y: 5), control: CGPoint(x: 11, y: 9))
            body.closeSubpath()
            context.setFillColor(col(0x3B82F6)); context.addPath(body); context.fillPath()
            let fins = CGMutablePath()
            fins.move(to: CGPoint(x: 11.5, y: 17)); fins.addLine(to: CGPoint(x: 7.5, y: 22.5)); fins.addLine(to: CGPoint(x: 12.5, y: 21)); fins.closeSubpath()
            fins.move(to: CGPoint(x: 20.5, y: 17)); fins.addLine(to: CGPoint(x: 24.5, y: 22.5)); fins.addLine(to: CGPoint(x: 19.5, y: 21)); fins.closeSubpath()
            context.setFillColor(col(0xEF4444)); context.addPath(fins); context.fillPath()
            fillCircle(16, 13.5, 2.6, 0xFFFFFF)
            fillCircle(16, 13.5, 1.5, 0x93C5FD)
            let flame = CGMutablePath()
            flame.move(to: CGPoint(x: 13.5, y: 22.5)); flame.addLine(to: CGPoint(x: 16, y: 27.5)); flame.addLine(to: CGPoint(x: 18.5, y: 22.5)); flame.closeSubpath()
            context.setFillColor(col(0xF59E0B)); context.addPath(flame); context.fillPath()

        case "sticker-trophy", "trophy":
            drawBadgeBase(0xFEF3C7, 0xF59E0B)
            fillRoundRect(11, 7, 10, 9.5, 3, 0xF59E0B)
            context.setStrokeColor(col(0xD97706)); context.setLineWidth(1.6)
            context.strokeEllipse(in: CGRect(x: 7.5, y: 8.5, width: 4.5, height: 5.5))
            context.strokeEllipse(in: CGRect(x: 20, y: 8.5, width: 4.5, height: 5.5))
            fillRoundRect(14.5, 16, 3, 5, 1, 0xD97706)
            fillRoundRect(10.5, 21, 11, 3.5, 1.5, 0xB45309)

        case "sticker-lightbulb", "lightbulb", "idea":
            drawBadgeBase(0xFEF9C3, 0xEAB308)
            fillCircle(16, 13, 6.8, 0xFACC15)
            fillRoundRect(12.8, 18.5, 6.4, 3.5, 1.2, 0xFACC15)
            fillRoundRect(12.5, 22.2, 7, 2.2, 1, 0x64748B)
            fillRoundRect(13.5, 24.8, 5, 1.8, 0.9, 0x475569)
            fillCircle(14, 11, 1.8, 0xFFFFFF, 0.7)

        case "sticker-target", "target":
            drawBadgeBase(0xFEE2E2, 0xEF4444)
            fillCircle(16, 16, 10.5, 0xEF4444)
            fillCircle(16, 16, 7.2, 0xFFFFFF)
            fillCircle(16, 16, 4.2, 0xEF4444)
            fillCircle(16, 16, 1.8, 0xFFFFFF)

        case "sticker-chart", "chart":
            drawBadgeBase(0xECFDF5, 0x10B981)
            fillRoundRect(7.5, 17, 4, 7.5, 1.2, 0x3B82F6)
            fillRoundRect(14, 12.5, 4, 12, 1.2, 0x10B981)
            fillRoundRect(20.5, 8.5, 4, 16, 1.2, 0xF59E0B)
            context.setStrokeColor(col(darkMode ? 0x34D399 : 0x047857)); context.setLineWidth(1.5)
            context.move(to: CGPoint(x: 6.5, y: 25)); context.addLine(to: CGPoint(x: 25.5, y: 25)); context.strokePath()

        case "sticker-briefcase", "briefcase":
            drawBadgeBase(0xEDE9FE, 0x7C3AED)
            context.setStrokeColor(col(darkMode ? 0xA78BFA : 0x6D28D9)); context.setLineWidth(1.8)
            context.addPath(CGPath(roundedRect: CGRect(x: 12.5, y: 8, width: 7, height: 4), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            context.strokePath()
            fillRoundRect(7, 11.5, 18, 12.5, 2.5, 0x7C3AED)
            fillRoundRect(7, 15.5, 18, 2, 0.5, 0x5B21B6)
            fillRoundRect(14.5, 14.8, 3, 3.4, 0.8, 0xFDE047)

        case "sticker-calendar", "calendar":
            drawBadgeBase(0xE0F2FE, 0x0284C7)
            fillRoundRect(7.5, 9, 17, 15.5, 2.5, 0xFFFFFF)
            fillRoundRect(7.5, 9, 17, 5, 2.5, 0xEF4444)
            fillRoundRect(11, 7, 2.2, 4, 1, 0x334155)
            fillRoundRect(18.8, 7, 2.2, 4, 1, 0x334155)
            for row in 0..<2 {
                for colIdx in 0..<3 {
                    fillRoundRect(10 + CGFloat(colIdx) * 4.5, 16 + CGFloat(row) * 3.8, 2.8, 2.4, 0.6, 0x0284C7)
                }
            }

        case "sticker-clock", "clock":
            drawBadgeBase(0xF3E8FF, 0x9333EA)
            fillCircle(16, 16, 10, 0xFFFFFF)
            context.setStrokeColor(col(0x9333EA)); context.setLineWidth(2)
            context.strokeEllipse(in: CGRect(x: 6, y: 6, width: 20, height: 20))
            context.setStrokeColor(col(0x581C87)); context.setLineWidth(1.8)
            context.move(to: CGPoint(x: 16, y: 10)); context.addLine(to: CGPoint(x: 16, y: 16)); context.addLine(to: CGPoint(x: 20.5, y: 18.5)); context.strokePath()
            fillCircle(16, 16, 1.5, 0x9333EA)

        case "sticker-checklist", "checklist":
            drawBadgeBase(0xDCFCE7, 0x16A34A)
            fillRoundRect(8.5, 7, 15, 18.5, 2.5, 0xFFFFFF)
            context.setStrokeColor(col(0x16A34A)); context.setLineWidth(1.6)
            for row in 0..<3 {
                let y = 11.5 + CGFloat(row) * 5
                context.move(to: CGPoint(x: 11, y: y)); context.addLine(to: CGPoint(x: 12.5, y: y + 1.5)); context.addLine(to: CGPoint(x: 15, y: y - 1.5))
                context.move(to: CGPoint(x: 17, y: y)); context.addLine(to: CGPoint(x: 21.5, y: y))
            }
            context.strokePath()

        case "sticker-book", "book":
            drawBadgeBase(0xFEF2F2, self == .canvas ? 0xDC2626 : 0x3B82F6)
            fillRoundRect(7.5, 9, 8.5, 14.5, 1.8, 0x3B82F6)
            fillRoundRect(16, 9, 8.5, 14.5, 1.8, 0x2563EB)
            fillRoundRect(9, 10.8, 5.5, 10.5, 1, 0xFFFFFF)
            fillRoundRect(17.5, 10.8, 5.5, 10.5, 1, 0xF8FAFC)

        case "sticker-gradcap", "sticker-graduation", "graduation":
            drawBadgeBase(0xE0E7FF, 0x4F46E5)
            let cap = CGMutablePath()
            cap.move(to: CGPoint(x: 16, y: 8)); cap.addLine(to: CGPoint(x: 26, y: 13.5))
            cap.addLine(to: CGPoint(x: 16, y: 19)); cap.addLine(to: CGPoint(x: 6, y: 13.5)); cap.closeSubpath()
            context.setFillColor(col(darkMode ? 0x818CF8 : 0x312E81)); context.addPath(cap); context.fillPath()
            fillRoundRect(11, 17, 10, 5.5, 2, darkMode ? 0x6366F1 : 0x4338CA)
            context.setStrokeColor(col(0xF59E0B)); context.setLineWidth(1.5)
            context.move(to: CGPoint(x: 24, y: 14.5)); context.addLine(to: CGPoint(x: 24, y: 22)); context.strokePath()
            fillCircle(24, 22.5, 1.5, 0xF59E0B)

        case "sticker-atom", "atom":
            drawBadgeBase(0xECFEFF, 0x0891B2)
            context.setStrokeColor(col(0x06B6D4)); context.setLineWidth(1.5)
            for angle in [CGFloat(0), CGFloat.pi / 3, -CGFloat.pi / 3] {
                context.saveGState()
                context.translateBy(x: 16, y: 16)
                context.rotate(by: angle)
                context.strokeEllipse(in: CGRect(x: -10, y: -4.2, width: 20, height: 8.4))
                context.restoreGState()
            }
            fillCircle(16, 16, 2.6, darkMode ? 0x22D3EE : 0x0E7490)

        case "sticker-smile", "smile":
            fillCircle(16, 16, 13.5, 0xFACC15)
            fillCircle(11.5, 13, 1.8, 0x422006)
            fillCircle(20.5, 13, 1.8, 0x422006)
            context.setStrokeColor(col(0x422006)); context.setLineWidth(2)
            let smile = CGMutablePath()
            smile.move(to: CGPoint(x: 10.5, y: 18.5))
            smile.addQuadCurve(to: CGPoint(x: 21.5, y: 18.5), control: CGPoint(x: 16, y: 24.5))
            context.addPath(smile); context.strokePath()

        case "sticker-fire", "fire":
            drawBadgeBase(0xFFF7ED, 0xEA580C)
            let outer = CGMutablePath()
            outer.move(to: CGPoint(x: 16, y: 5.5))
            outer.addQuadCurve(to: CGPoint(x: 23.5, y: 18), control: CGPoint(x: 24, y: 11))
            outer.addQuadCurve(to: CGPoint(x: 16, y: 26), control: CGPoint(x: 23, y: 25))
            outer.addQuadCurve(to: CGPoint(x: 8.5, y: 18), control: CGPoint(x: 9, y: 25))
            outer.addQuadCurve(to: CGPoint(x: 16, y: 5.5), control: CGPoint(x: 8.5, y: 11))
            outer.closeSubpath()
            context.setFillColor(col(0xF97316)); context.addPath(outer); context.fillPath()
            fillCircle(16, 20.5, 4, 0xFDE047)

        case "sticker-heart", "heart":
            drawBadgeBase(0xFCE7F3, 0xEC4899)
            let h = CGMutablePath()
            h.move(to: CGPoint(x: 16, y: 25))
            h.addCurve(to: CGPoint(x: 6.5, y: 13), control1: CGPoint(x: 9, y: 20), control2: CGPoint(x: 5.5, y: 16.5))
            h.addCurve(to: CGPoint(x: 16, y: 11.5), control1: CGPoint(x: 8, y: 7.5), control2: CGPoint(x: 13.5, y: 7.5))
            h.addCurve(to: CGPoint(x: 25.5, y: 13), control1: CGPoint(x: 18.5, y: 7.5), control2: CGPoint(x: 24, y: 7.5))
            h.addCurve(to: CGPoint(x: 16, y: 25), control1: CGPoint(x: 26.5, y: 16.5), control2: CGPoint(x: 23, y: 20))
            h.closeSubpath()
            context.setFillColor(col(0xEC4899)); context.addPath(h); context.fillPath()

        case "sticker-thumbsup", "thumbsup":
            drawBadgeBase(0xDBEAFE, 0x2563EB)
            fillRoundRect(8, 15, 4.5, 9, 1.5, 0x1D4ED8)
            fillRoundRect(13, 14, 10, 10, 2.5, 0x3B82F6)
            fillRoundRect(14.5, 8.5, 4, 7, 2, 0x3B82F6)

        case "sticker-crown", "crown":
            drawBadgeBase(0xFEF3C7, 0xD97706)
            let crown = CGMutablePath()
            crown.move(to: CGPoint(x: 7, y: 22.5)); crown.addLine(to: CGPoint(x: 7, y: 12.5))
            crown.addLine(to: CGPoint(x: 12, y: 16.5)); crown.addLine(to: CGPoint(x: 16, y: 9.5))
            crown.addLine(to: CGPoint(x: 20, y: 16.5)); crown.addLine(to: CGPoint(x: 25, y: 12.5))
            crown.addLine(to: CGPoint(x: 25, y: 22.5)); crown.closeSubpath()
            context.setFillColor(col(0xF59E0B)); context.addPath(crown); context.fillPath()
            fillCircle(16, 18.5, 1.8, 0xEF4444)

        case "sticker-diamond", "diamond":
            drawBadgeBase(0xE0F2FE, 0x0EA5E9)
            let d = CGMutablePath()
            d.move(to: CGPoint(x: 11, y: 9)); d.addLine(to: CGPoint(x: 21, y: 9))
            d.addLine(to: CGPoint(x: 25.5, y: 14.5)); d.addLine(to: CGPoint(x: 16, y: 25))
            d.addLine(to: CGPoint(x: 6.5, y: 14.5)); d.closeSubpath()
            context.setFillColor(col(0x38BDF8)); context.addPath(d); context.fillPath()
            context.setStrokeColor(col(0xFFFFFF, 0.7)); context.setLineWidth(1.2)
            context.move(to: CGPoint(x: 6.5, y: 14.5)); context.addLine(to: CGPoint(x: 25.5, y: 14.5)); context.strokePath()

        case "sticker-megaphone", "megaphone":
            drawBadgeBase(0xFFE4E6, 0xE11D48)
            let cone = CGMutablePath()
            cone.move(to: CGPoint(x: 8, y: 14)); cone.addLine(to: CGPoint(x: 22, y: 8.5))
            cone.addLine(to: CGPoint(x: 22, y: 22.5)); cone.addLine(to: CGPoint(x: 8, y: 18)); cone.closeSubpath()
            context.setFillColor(col(0xE11D48)); context.addPath(cone); context.fillPath()
            fillRoundRect(10.5, 18, 3.2, 6, 1.2, darkMode ? 0x94A3B8 : 0x475569)

        case "sticker-arrow-up", "arrow-up":
            drawBadgeBase(0xDCFCE7, 0x16A34A)
            let arr = CGMutablePath()
            arr.move(to: CGPoint(x: 16, y: 7)); arr.addLine(to: CGPoint(x: 24, y: 16))
            arr.addLine(to: CGPoint(x: 19, y: 16)); arr.addLine(to: CGPoint(x: 19, y: 24.5))
            arr.addLine(to: CGPoint(x: 13, y: 24.5)); arr.addLine(to: CGPoint(x: 13, y: 16))
            arr.addLine(to: CGPoint(x: 8, y: 16)); arr.closeSubpath()
            context.setFillColor(col(0x16A34A)); context.addPath(arr); context.fillPath()

        case "sticker-bolt", "bolt":
            drawBadgeBase(0xFFF7E0, 0xEA580C)
            let bolt = CGMutablePath()
            bolt.move(to: CGPoint(x: 18, y: 5.5))
            bolt.addLine(to: CGPoint(x: 9.5, y: 17))
            bolt.addLine(to: CGPoint(x: 15.5, y: 17))
            bolt.addLine(to: CGPoint(x: 14, y: 26.5))
            bolt.addLine(to: CGPoint(x: 22.5, y: 15))
            bolt.addLine(to: CGPoint(x: 16.5, y: 15))
            bolt.closeSubpath()
            context.setFillColor(col(0xEA580C)); context.addPath(bolt); context.fillPath()

        case "sticker-pencil", "pencil":
            drawBadgeBase(0xFDF2F8, 0xDB2777)
            let body = CGMutablePath()
            body.move(to: CGPoint(x: 20.5, y: 7.5))
            body.addLine(to: CGPoint(x: 24.5, y: 11.5))
            body.addLine(to: CGPoint(x: 13, y: 23))
            body.addLine(to: CGPoint(x: 9, y: 19))
            body.closeSubpath()
            context.setFillColor(col(0xDB2777)); context.addPath(body); context.fillPath()
            let tip = CGMutablePath()
            tip.move(to: CGPoint(x: 9, y: 19))
            tip.addLine(to: CGPoint(x: 13, y: 23))
            tip.addLine(to: CGPoint(x: 7.5, y: 24.5))
            tip.closeSubpath()
            context.setFillColor(col(0xF59E0B)); context.addPath(tip); context.fillPath()

        case "sticker-sparkles", "sparkles":
            drawBadgeBase(0xF3EEFF, 0x8B5CF6)
            func drawSpark(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ hex: Int) {
                let s = CGMutablePath()
                s.move(to: CGPoint(x: cx, y: cy - r))
                s.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx, y: cy))
                s.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx, y: cy))
                s.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx, y: cy))
                s.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx, y: cy))
                s.closeSubpath()
                context.setFillColor(col(hex)); context.addPath(s); context.fillPath()
            }
            drawSpark(14.5, 16.5, 8.5, 0x8B5CF6)
            drawSpark(22.5, 10, 4.2, 0xA78BFA)
            drawSpark(22, 22, 3, 0xC4B5FD)

        case "sticker-shield", "shield":
            drawBadgeBase(0xEBF3FF, 0x2B7DE9)
            let sh = CGMutablePath()
            sh.move(to: CGPoint(x: 16, y: 6.5))
            sh.addLine(to: CGPoint(x: 24, y: 9.8))
            sh.addLine(to: CGPoint(x: 24, y: 16.5))
            sh.addQuadCurve(to: CGPoint(x: 16, y: 25.5), control: CGPoint(x: 24, y: 22.5))
            sh.addQuadCurve(to: CGPoint(x: 8, y: 16.5), control: CGPoint(x: 8, y: 22.5))
            sh.addLine(to: CGPoint(x: 8, y: 9.8))
            sh.closeSubpath()
            context.setFillColor(col(0x2B7DE9)); context.addPath(sh); context.fillPath()
            context.setStrokeColor(col(0xFFFFFF)); context.setLineWidth(2.2)
            context.move(to: CGPoint(x: 12.2, y: 16.2))
            context.addLine(to: CGPoint(x: 15, y: 19))
            context.addLine(to: CGPoint(x: 20.2, y: 13.4))
            context.strokePath()

        case "sticker-next", "next":
            drawBadgeBase(0xEBF3FF, 0x2B7DE9)
            fillCircle(16, 16, 10.5, 0x2B7DE9)
            let arrow = CGMutablePath()
            arrow.move(to: CGPoint(x: 11, y: 14)); arrow.addLine(to: CGPoint(x: 16.5, y: 14))
            arrow.addLine(to: CGPoint(x: 16.5, y: 11)); arrow.addLine(to: CGPoint(x: 22.5, y: 16))
            arrow.addLine(to: CGPoint(x: 16.5, y: 21)); arrow.addLine(to: CGPoint(x: 16.5, y: 18))
            arrow.addLine(to: CGPoint(x: 11, y: 18)); arrow.closeSubpath()
            context.setFillColor(col(0xFFFFFF)); context.addPath(arrow); context.fillPath()

        case "sticker-cycle", "cycle":
            drawBadgeBase(0xE6F8FA, 0x0891B2)
            context.setStrokeColor(col(darkMode ? 0x22D3EE : 0x0891B2)); context.setLineWidth(2.4)
            let topArc = CGMutablePath()
            topArc.addArc(center: CGPoint(x: 16, y: 16), radius: 8.2, startAngle: -.pi * 0.85, endAngle: -.pi * 0.15, clockwise: false)
            context.addPath(topArc); context.strokePath()
            let botArc = CGMutablePath()
            botArc.addArc(center: CGPoint(x: 16, y: 16), radius: 8.2, startAngle: .pi * 0.15, endAngle: .pi * 0.85, clockwise: false)
            context.addPath(botArc); context.strokePath()
            let h1 = CGMutablePath()
            h1.move(to: CGPoint(x: 24.5, y: 12.5)); h1.addLine(to: CGPoint(x: 20.5, y: 12.5)); h1.addLine(to: CGPoint(x: 23.5, y: 8.5)); h1.closeSubpath()
            context.setFillColor(col(darkMode ? 0x22D3EE : 0x0891B2)); context.addPath(h1); context.fillPath()
            let h2 = CGMutablePath()
            h2.move(to: CGPoint(x: 7.5, y: 19.5)); h2.addLine(to: CGPoint(x: 11.5, y: 19.5)); h2.addLine(to: CGPoint(x: 8.5, y: 23.5)); h2.closeSubpath()
            context.setFillColor(col(darkMode ? 0x22D3EE : 0x0891B2)); context.addPath(h2); context.fillPath()

        case "sticker-branch", "branch":
            drawBadgeBase(0xF3EEFF, 0x7C3AED)
            context.setStrokeColor(col(darkMode ? 0xA78BFA : 0x7C3AED)); context.setLineWidth(2.2)
            context.move(to: CGPoint(x: 11, y: 24)); context.addLine(to: CGPoint(x: 11, y: 9.5)); context.strokePath()
            let fork = CGMutablePath()
            fork.move(to: CGPoint(x: 11, y: 18.5))
            fork.addQuadCurve(to: CGPoint(x: 21, y: 11.5), control: CGPoint(x: 18, y: 18.5))
            context.addPath(fork); context.strokePath()
            fillCircle(11, 23, 2.6, darkMode ? 0xA78BFA : 0x7C3AED)
            fillCircle(11, 9.5, 2.6, darkMode ? 0xA78BFA : 0x7C3AED)
            fillCircle(21, 11.5, 2.6, darkMode ? 0xC084FC : 0x9333EA)

        case "sticker-pin", "pin":
            drawBadgeBase(0xFFEDE9, 0xDC2626)
            fillRoundRect(11.5, 7, 9, 4.5, 2, 0xDC2626)
            let mid = CGMutablePath()
            mid.move(to: CGPoint(x: 13, y: 11.5)); mid.addLine(to: CGPoint(x: 19, y: 11.5))
            mid.addLine(to: CGPoint(x: 21.5, y: 18)); mid.addLine(to: CGPoint(x: 10.5, y: 18)); mid.closeSubpath()
            context.setFillColor(col(0xEF4444)); context.addPath(mid); context.fillPath()
            context.setStrokeColor(col(darkMode ? 0x94A3B8 : 0x64748B)); context.setLineWidth(2)
            context.move(to: CGPoint(x: 16, y: 18)); context.addLine(to: CGPoint(x: 16, y: 25.5)); context.strokePath()

        default:
            drawBadgeBase(0xFEF3C7, 0xF59E0B)
            let star = CGMutablePath()
            for i in 0..<10 {
                let angle = -CGFloat.pi / 2 + CGFloat(i) * CGFloat.pi / 5
                let r: CGFloat = i.isMultiple(of: 2) ? 10 : 4.6
                let pt = CGPoint(x: 16 + cos(angle) * r, y: 16 + sin(angle) * r)
                if i == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
            }
            star.closeSubpath()
            context.setFillColor(col(0xF59E0B)); context.addPath(star); context.fillPath()
        }
    }
}
