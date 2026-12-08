import SwiftUI
import AppKit
import MindMapCanvas

/// Stable marker identifiers are stored in mind-map archives. Display names and
/// picker geometry are independent of IDs; legacy IDs retain their meaning.
public struct MarkerDescriptor: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
}
public struct MarkerGroup: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let markers: [MarkerDescriptor]
}

public enum MarkerCatalog {
    private static func group(_ id: String, _ name: String, _ values: [(String, String)]) -> MarkerGroup {
        .init(id: id, name: name, markers: values.map { .init(id: $0.0, name: $0.1) })
    }

    // Exact identifiers shared with the native canvas. Keep legacy quarter
    // aliases separate from the new odd eighths; task-1 still means 25%.
    private static let progressIDs = [
        "task-start", "task-1oct", "task-quarter", "task-3oct", "task-half",
        "task-5oct", "task-3quar", "task-7oct", "task-done"
    ]
    public static let groups: [MarkerGroup] = [
        group("priority", "Priority", (1...7).map { ("priority-\($0)", "Priority \($0)") }),
        group("task", "Task Progress", [
            ("task-start", "Not started"), ("task-1oct", "12.5%"),
            ("task-quarter", "25%"), ("task-3oct", "37.5%"),
            ("task-half", "50%"), ("task-5oct", "62.5%"),
            ("task-3quar", "75%"), ("task-7oct", "87.5%"), ("task-done", "Completed")
        ]),
        group("flag", "Flag", [("flag-red","Red flag"), ("flag-orange","Orange flag"),
            ("flag-yellow","Yellow flag"), ("flag-green","Green flag"), ("flag-blue","Blue flag"), ("flag-purple","Purple flag")]),
        group("star", "Star", [("star","Yellow star"), ("star-red","Red star"),
            ("star-blue","Blue star"), ("star-green","Green star"), ("star-purple","Purple star")]),
        group("arrow", "Arrow", [("arrow-up","Up"), ("arrow-right","Right"),
            ("arrow-down","Down"), ("arrow-left","Left"), ("arrow-up-right","Up right"), ("arrow-down-right","Down right")]),
        group("smiley", "Smiley", [("smiley-smile","Happy"), ("smiley-laugh","Laughing"),
            ("smiley-neutral","Neutral"), ("smiley-sad","Sad"), ("smiley-angry","Angry"), ("smiley-surprise","Surprised")]),
        group("symbol", "Symbol", [("symbol-check","Check"), ("symbol-cross","Cross"),
            ("symbol-question","Question"), ("symbol-warning","Warning"), ("symbol-info","Information"), ("important","Important")]),
        group("misc", "Miscellaneous", [("idea","Idea"), ("people","People"), ("heart","Heart"),
            ("clock","Clock"), ("lock","Lock"), ("lightning","Lightning")])
    ]
    private static let aliases: [String: String] = [
        "star-yellow": "star", "smiley": "smiley-smile", "question": "symbol-question",
        "warning": "symbol-warning", "task-3quarter": "task-3quar", "task-three-quarter": "task-3quar",
        "task-0": "task-start", "task-1": "task-quarter", "task-2": "task-half",
        "task-3": "task-3quar", "task-4": "task-done",
        "task-complete": "task-done", "task-completed": "task-done",
        "task-1eighth": "task-1oct", "task-3eighth": "task-3oct",
        "task-5eighth": "task-5oct", "task-7eighth": "task-7oct",
        "symbol-right": "symbol-check", "symbol-wrong": "symbol-cross"
    ]
    private static let legacyPriorityNames = ["priority-8": "Priority 8", "priority-9": "Priority 9"]
    private static let names = Dictionary(uniqueKeysWithValues: groups.flatMap { group in
        group.markers.map { ($0.id, $0.name) }
    })
    private static let groupIDs = Dictionary(uniqueKeysWithValues: groups.flatMap { group in
        group.markers.map { ($0.id, group.id) }
    })
    public static func canonical(_ id: String) -> String {
        let key = id.lowercased()
        if let alias = aliases[key] { return alias }
        return names[key] != nil || legacyPriorityNames[key] != nil ? key : id
    }
    public static func name(for id: String) -> String {
        let key = canonical(id)
        return names[key] ?? legacyPriorityNames[key] ?? id
    }
    public static func localizedGroupName(for groupID: String, fallback: String, chinese: Bool) -> String {
        guard chinese else { return fallback }
        switch groupID {
        case "priority": return "优先级"
        case "task": return "任务进度"
        case "flag": return "旗帜"
        case "star": return "星标"
        case "arrow": return "箭头"
        case "smiley": return "表情"
        case "symbol": return "符号"
        case "misc": return "其他"
        default: return fallback
        }
    }
    public static func localizedName(for id: String, chinese: Bool) -> String {
        guard chinese else { return name(for: id) }
        let key = canonical(id)
        if key.hasPrefix("priority-"), let n = Int(key.dropFirst("priority-".count)) {
            return "优先级 \(n)"
        }
        switch key {
        case "task-start": return "未开始"
        case "task-1oct": return "12.5%"
        case "task-quarter": return "25%"
        case "task-3oct": return "37.5%"
        case "task-half": return "50%"
        case "task-5oct": return "62.5%"
        case "task-3quar": return "75%"
        case "task-7oct": return "87.5%"
        case "task-done": return "已完成"
        case "flag-red": return "红旗"
        case "flag-orange": return "橙旗"
        case "flag-yellow": return "黄旗"
        case "flag-green": return "绿旗"
        case "flag-blue": return "蓝旗"
        case "flag-purple": return "紫旗"
        case "star": return "黄星"
        case "star-red": return "红星"
        case "star-blue": return "蓝星"
        case "star-green": return "绿星"
        case "star-purple": return "紫星"
        case "arrow-up": return "向上"
        case "arrow-right": return "向右"
        case "arrow-down": return "向下"
        case "arrow-left": return "向左"
        case "arrow-up-right": return "右上"
        case "arrow-down-right": return "右下"
        case "smiley-smile": return "开心"
        case "smiley-laugh": return "大笑"
        case "smiley-neutral": return "平静"
        case "smiley-sad": return "难过"
        case "smiley-angry": return "生气"
        case "smiley-surprise": return "惊讶"
        case "symbol-check": return "勾选"
        case "symbol-cross": return "叉号"
        case "symbol-question": return "疑问"
        case "symbol-warning": return "警告"
        case "symbol-info": return "信息"
        case "important": return "重要"
        case "idea": return "灵感"
        case "people": return "人物"
        case "heart": return "喜爱"
        case "clock": return "时钟"
        case "lock": return "锁定"
        case "lightning": return "闪电"
        default: return name(for: id)
        }
    }
    public static func groupID(for id: String) -> String? {
        let key = canonical(id)
        return legacyPriorityNames[key] != nil ? "priority" : groupIDs[key]
    }
    public static func contains(_ id: String, in selection: [String]) -> Bool {
        let key = canonical(id)
        return selection.contains { canonical($0) == key }
    }
    /// Fraction in 0...1 for known task markers, nil for custom identifiers.
    public static func taskProgress(for id: String) -> Double? {
        guard let index = progressIDs.firstIndex(of: canonical(id)) else { return nil }
        return Double(index) / 8
    }
    /// Nearest eighth for the task panel's 0...100 percent progress.
    /// Completion is reserved for 100%; rounding must not show a false check.
    public static func progressMarker(for percent: Double) -> String {
        guard percent.isFinite else { return progressIDs[0] }
        if percent >= 100 { return progressIDs[8] }
        let index = min(7, Int((max(0, percent) * 0.08).rounded()))
        return progressIDs[index]
    }
    public static func progressMarker(for percent: Int) -> String {
        progressMarker(for: Double(percent))
    }
    /// A second choice in the same group replaces the first, retaining its
    /// position. Clicking a selected choice removes it; unrelated/custom IDs stay.
    public static func toggled(_ id: String, in selection: [String]) -> [String] {
        let key = canonical(id)
        if contains(key, in: selection) { return selection.filter { canonical($0) != key } }
        guard let group = groupID(for: key), group != "misc" else { return selection + [id] }
        var result = selection
        if let index = result.firstIndex(where: { groupID(for: $0) == group }) {
            result[index] = id
            for other in result.indices.reversed() where other != index && groupID(for: result[other]) == group {
                result.remove(at: other)
            }
        } else { result.append(id) }
        return result
    }
}

/// Crisp 20-point vector badges. Artwork has a quiet optical margin and
/// stable semantic colors across both application appearances.
public struct MarkerGlyph: View {
    public let id: String
    public var size: CGFloat
    public init(_ id: String, size: CGFloat = 20) {
        self.id = id
        self.size = size.isFinite ? max(0, size) : 20
    }
    public var body: some View {
        let resolvedSize = size.isFinite ? max(0, size) : 20
        Canvas { context, dimensions in
            guard dimensions.width.isFinite, dimensions.height.isFinite,
                  dimensions.width > 0, dimensions.height > 0 else { return }
            var c = context
            let scale = min(dimensions.width, dimensions.height) / 20
            guard scale.isFinite, scale > 0 else { return }
            c.translateBy(x: (dimensions.width - 20 * scale) / 2, y: (dimensions.height - 20 * scale) / 2)
            c.scaleBy(x: scale, y: scale)
            paint(MarkerCatalog.canonical(id), into: c)
        }
        .frame(width: resolvedSize, height: resolvedSize)
        .accessibilityLabel(MarkerCatalog.name(for: id))
    }

    private func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    private func circle(_ x: CGFloat, _ y: CGFloat, _ diameter: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter))
    }
    private func points(_ values: [(CGFloat, CGFloat)], close: Bool = false) -> Path {
        Path { p in
            guard let first = values.first else { return }
            p.move(to: pt(first.0, first.1))
            for v in values.dropFirst() { p.addLine(to: pt(v.0, v.1)) }
            if close { p.closeSubpath() }
        }
    }
    private func line(_ p: Path, _ c: GraphicsContext, _ ink: Color, _ width: CGFloat = 1.45) {
        c.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    private func fill(_ p: Path, _ c: GraphicsContext, _ ink: Color) {
        c.fill(p, with: .color(ink))
    }
    private func label(_ value: String, _ c: GraphicsContext, ink: Color, size: CGFloat = 11.4) {
        c.draw(Text(value).font(.system(size: size, weight: .semibold).monospacedDigit())
            .foregroundColor(ink), at: pt(10, 10))
    }
    private func hue(_ id: String) -> Color {
        switch id.split(separator: "-").last {
        case "red": color(0xE94E50)
        case "orange": color(0xF38B39)
        case "yellow": color(0xF5BE3C)
        case "green": color(0x42B77A)
        case "blue": color(0x4C91EA)
        case "purple": color(0x9C72DF)
        default: color(0xF5BE3C)
        }
    }
    /// A softly rounded five-point star is less noisy at node size than a
    /// thin outline or overlapping highlight strokes.
    private func star() -> Path {
        let vertices = (0..<10).map { i -> CGPoint in
            let angle = CGFloat(i) * .pi / 5 - .pi / 2
            let radius: CGFloat = i.isMultiple(of: 2) ? 5.6 : 2.55
            return pt(10 + cos(angle) * radius, 10 + sin(angle) * radius)
        }
        func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            pt(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
        }
        return Path { p in
            for i in vertices.indices {
                let v = vertices[i], prior = vertices[(i + 9) % 10], next = vertices[(i + 1) % 10]
                let start = mix(v, prior, 0.11), end = mix(v, next, 0.11)
                if i == 0 { p.move(to: start) } else { p.addLine(to: start) }
                p.addQuadCurve(to: end, control: v)
            }
            p.closeSubpath()
        }
    }
    private func paint(_ key: String, into c: GraphicsContext) {
        let white = Color.white
        let brown = color(0x493A20)
        let blue = color(0x4594E8)
        let green = color(0x46B780)
        let disc = circle(1.8, 1.8, 16.4)
        if MarkerCatalog.groupID(for: key) == "priority",
           let n = Int(key.dropFirst(9)), (1...9).contains(n) {
            // Flat discs match the current Marker panel; keep these values and
            // the white numeral synchronized with CanvasMarkerArtwork.
            let tones: [UInt32] = [
                0xE94E50, 0xF38B39, 0xF5BE3C, 0x42B77A, 0x4C91EA,
                0x9C72DF, 0x8B95A5, 0x728094, 0x728094
            ]
            fill(disc, c, color(tones[n-1]))
            label(String(n), c, ink: white, size: 12.1)
            return
        }
        if let fraction = MarkerCatalog.taskProgress(for: key) {
            if fraction == 1 {
                fill(disc, c, green)
                line(points([(5.8,10.2),(8.6,13),(14.2,7.2)]), c, white, 1.8)
            } else {
                let ring = circle(2.7,2.7,14.6)
                fill(ring, c, green.opacity(0.06))
                if fraction == 0 {
                    fill(points([(8.2,6.5),(13.1,10),(8.2,13.5)], close: true), c, green)
                } else {
                    let wedge = Path { p in
                        p.move(to: pt(10,10))
                        p.addArc(center: pt(10,10), radius: 6.1, startAngle: .degrees(-90),
                                 endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
                        p.closeSubpath()
                    }
                    fill(wedge, c, green)
                }
                line(ring, c, green)
            }
            return
        }
        switch MarkerCatalog.groupID(for: key) {
        case "flag":
            fill(disc, c, hue(key))
            let flag = Path { p in
                p.move(to: pt(6.4,5.2))
                p.addQuadCurve(to: pt(10.2,5.6), control: pt(8.4,4.6))
                p.addQuadCurve(to: pt(14,5.2), control: pt(12.2,6.2))
                p.addLine(to: pt(14,11.2))
                p.addQuadCurve(to: pt(10.2,11.6), control: pt(12.2,12.2))
                p.addQuadCurve(to: pt(6.4,11.2), control: pt(8.4,10.6))
                p.closeSubpath()
            }
            fill(flag, c, white)
            line(points([(6.1,5),(6.1,15.1)]), c, white, 1.25)
            return
        case "star":
            fill(disc, c, hue(key))
            fill(star(), c, white)
            return
        case "arrow":
            let angle: Double
            switch key {
            case "arrow-up": angle = -90
            case "arrow-down": angle = 90
            case "arrow-left": angle = 180
            case "arrow-up-right": angle = -45
            case "arrow-down-right": angle = 45
            default: angle = 0
            }
            var rotated = c
            rotated.translateBy(x: 10, y: 10); rotated.rotate(by: .degrees(angle)); rotated.translateBy(x: -10, y: -10)
            let arrow = Path { p in
                p.move(to: pt(2.7,8)); p.addLine(to: pt(10.3,8)); p.addLine(to: pt(10.3,4.6))
                p.addQuadCurve(to: pt(11.2,4.2), control: pt(10.3,3.8))
                p.addLine(to: pt(17.2,9.4)); p.addQuadCurve(to: pt(17.2,10.6), control: pt(18,10))
                p.addLine(to: pt(11.2,15.8)); p.addQuadCurve(to: pt(10.3,15.4), control: pt(10.3,16.2))
                p.addLine(to: pt(10.3,12)); p.addLine(to: pt(2.7,12)); p.closeSubpath()
            }
            fill(arrow, rotated, color(0x4C91EA))
            return
        case "smiley":
            fill(disc, c, color(0xF5BE3C))
            let faceInk = color(0x694D22)
            fill(circle(5.5,6.4,1.8), c, faceInk); fill(circle(12.7,6.4,1.8), c, faceInk)
            if key == "smiley-angry" {
                line(points([(5.1,5.6),(7.7,6.6)]), c, faceInk, 1.1)
                line(points([(12.3,6.6),(14.9,5.6)]), c, faceInk, 1.1)
            }
            let mouth = Path { p in
                switch key {
                case "smiley-sad", "smiley-angry":
                    p.move(to: pt(6.7,13.8)); p.addQuadCurve(to: pt(13.3,13.8), control: pt(10,9.5))
                case "smiley-neutral":
                    p.move(to: pt(6.8,12.7)); p.addLine(to: pt(13.2,12.7))
                case "smiley-surprise":
                    p.addEllipse(in: CGRect(x: 8.4,y: 10.4,width: 3.2,height: 4.3))
                case "smiley-laugh":
                    p.move(to: pt(5.7,10.8)); p.addLine(to: pt(14.3,10.8))
                    p.addQuadCurve(to: pt(5.7,10.8), control: pt(10,19)); p.closeSubpath()
                default:
                    p.move(to: pt(6.5,11.2)); p.addQuadCurve(to: pt(13.5,11.2), control: pt(10,16.4))
                }
            }
            if key == "smiley-laugh" || key == "smiley-surprise" { fill(mouth,c,faceInk) }
            else { line(mouth,c,faceInk,1.35) }
            return
        default: break
        }
        switch key {
        case "symbol-check", "symbol-cross":
            fill(disc, c, key == "symbol-check" ? green : color(0xE94E50))
            if key == "symbol-check" { line(points([(5.8,10.2),(8.6,13),(14.2,7.2)]), c, white, 1.8) }
            else {
                line(points([(6.8,6.8),(13.2,13.2)]), c, white, 1.8)
                line(points([(13.2,6.8),(6.8,13.2)]), c, white, 1.8)
            }
        case "symbol-question", "symbol-info", "important":
            fill(disc, c, key == "important" ? color(0xE94E50) : blue)
            if key == "symbol-question" { label("?", c, ink: white, size: 12.6) }
            else {
                let info = key == "symbol-info"
                fill(circle(9.1, info ? 4.7 : 13.3, 1.8), c, white)
                line(points([(10, info ? 8.5 : 5.6),(10, info ? 14 : 10.9)]), c, white, 1.7)
            }
        case "symbol-warning":
            let triangle = Path { p in
                p.move(to: pt(8.8,3))
                p.addQuadCurve(to: pt(11.2,3), control: pt(10,0.8))
                p.addLine(to: pt(17.8,14.9))
                p.addQuadCurve(to: pt(16.5,17), control: pt(19,17))
                p.addLine(to: pt(3.5,17))
                p.addQuadCurve(to: pt(2.2,14.9), control: pt(1,17)); p.closeSubpath()
            }
            fill(triangle, c, color(0xF5BE3C))
            line(points([(10,6.8),(10,11.3)]), c, brown, 1.65); fill(circle(9.1,13.2,1.8), c, brown)
        case "idea":
            let bulb = Path { p in
                p.move(to: pt(7.4,13.7)); p.addLine(to: pt(7.4,12.5))
                p.addQuadCurve(to: pt(4.7,7.3), control: pt(4.7,9.7))
                p.addQuadCurve(to: pt(10,2), control: pt(4.7,2))
                p.addQuadCurve(to: pt(15.3,7.3), control: pt(15.3,2))
                p.addQuadCurve(to: pt(12.6,12.5), control: pt(15.3,9.7))
                p.addLine(to: pt(12.6,13.7)); p.closeSubpath()
            }
            fill(bulb, c, color(0xF5BE3C))
            line(points([(7.7,15.6),(12.3,15.6)]), c, color(0x718096))
            line(points([(8.7,17.5),(11.3,17.5)]), c, color(0x718096))
        case "people":
            let light = color(0x8FB7EB), dark = color(0x4C91EA)
            fill(circle(11.4,3.8,5), c, light)
            fill(Path { p in
                p.move(to: pt(10.5,16.6)); p.addLine(to: pt(17.8,16.6))
                p.addQuadCurve(to: pt(14.2,9.5), control: pt(17.8,9.5))
                p.addQuadCurve(to: pt(10.5,16.6), control: pt(10.5,9.5)); p.closeSubpath()
            }, c, light)
            fill(circle(4.1,2.9,6.5), c, dark)
            fill(Path { p in
                p.move(to: pt(1.8,17)); p.addLine(to: pt(12.9,17))
                p.addQuadCurve(to: pt(7.35,10.1), control: pt(12.9,10.1))
                p.addQuadCurve(to: pt(1.8,17), control: pt(1.8,10.1)); p.closeSubpath()
            }, c, dark)
        case "heart":
            let heart = Path { p in
                p.move(to: pt(10,17.3))
                p.addCurve(to: pt(2.5,6.4), control1: pt(4.5,13.1), control2: pt(1.2,10.1))
                p.addCurve(to: pt(10,5.4), control1: pt(4,1.7), control2: pt(8,2))
                p.addCurve(to: pt(17.5,6.4), control1: pt(12,2), control2: pt(16,1.7))
                p.addCurve(to: pt(10,17.3), control1: pt(18.8,10.1), control2: pt(15.5,13.1))
                p.closeSubpath()
            }
            fill(heart, c, color(0xE94E50))
        case "clock":
            let ring = circle(2.7,2.7,14.6)
            fill(ring,c,blue.opacity(0.08)); line(ring,c,blue)
            line(points([(10,5.8),(10,10),(13.2,11.7)]), c, blue)
        case "lock":
            let ink = color(0x718096)
            line(Path { p in
                p.move(to: pt(6.1,8.6)); p.addLine(to: pt(6.1,6))
                p.addCurve(to: pt(13.9,6), control1: pt(6.1,0.8), control2: pt(13.9,0.8))
                p.addLine(to: pt(13.9,8.6))
            }, c, ink, 1.6)
            fill(Path(roundedRect: CGRect(x:3.7,y:7.7,width:12.6,height:9.7), cornerRadius: 2.2),c,ink)
            fill(circle(9,10.7,2),c,white); line(points([(10,12.2),(10,14.1)]),c,white,1.1)
        case "lightning":
            fill(points([(11.6,1.8),(3,11.5),(8.8,11.5),(8.1,18.2),(17,8.4),(11.2,8.4)],close:true),c,color(0xF5BE3C))
        default:
            // Do not make a custom archive ID look like a different built-in.
            let tag = Path { p in
                p.move(to: pt(3,3.2)); p.addLine(to: pt(11.1,3.2)); p.addLine(to: pt(17.4,9.5))
                p.addQuadCurve(to: pt(17.4,11.1), control: pt(18.2,10.3))
                p.addLine(to: pt(11.1,17.4)); p.addQuadCurve(to: pt(9.6,17.4), control: pt(10.4,18.2))
                p.addLine(to: pt(3,10.8)); p.closeSubpath()
            }
            fill(tag,c,color(0x8291A8)); fill(circle(5,5.2,2.5),c,white)
        }
    }
}

/// Compact, embeddable picker shared by the details editor and workspace.
/// Seven 32-point targets fit the narrow drawer; the nine task markers wrap
/// to two rows instead of extending beyond the visible popover.
public struct MarkerPickerView: View {
    @Binding private var selection: [String]
    private var searchQuery: String
    private var onPickMarker: ((String) -> Void)?
    @Environment(\.mindMapLocalizedChinese) private var zh

    public init(selection: Binding<[String]>, searchQuery: String = "", onPickMarker: ((String) -> Void)? = nil) {
        self._selection = selection
        self.searchQuery = searchQuery
        self.onPickMarker = onPickMarker
    }

    private func balancedColumnCount(for itemCount: Int) -> Int {
        guard itemCount > 0 else { return 1 }
        if itemCount <= 7 { return itemCount }
        let rowCount = ceil(Double(itemCount) / 7.0)
        return max(1, Int(ceil(Double(itemCount) / rowCount)))
    }

    private var filteredGroups: [MarkerGroup] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return MarkerCatalog.groups }
        return MarkerCatalog.groups.compactMap { group in
            let zhGroup = MarkerCatalog.localizedGroupName(for: group.id, fallback: group.name, chinese: true)
            let matches = group.markers.filter {
                let zhName = MarkerCatalog.localizedName(for: $0.id, chinese: true)
                return $0.name.localizedCaseInsensitiveContains(q)
                    || zhName.localizedCaseInsensitiveContains(q)
                    || $0.id.localizedCaseInsensitiveContains(q)
                    || group.name.localizedCaseInsensitiveContains(q)
                    || zhGroup.localizedCaseInsensitiveContains(q)
            }
            return matches.isEmpty ? nil : MarkerGroup(id: group.id, name: group.name, markers: matches)
        }
    }

    public var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: MindMapTheme.Spacing.md, alignment: .leading)],
                  alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            ForEach(filteredGroups) { group in
                let displayGroupName = MarkerCatalog.localizedGroupName(for: group.id, fallback: group.name, chinese: zh)
                let cols = balancedColumnCount(for: group.markers.count)
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                    Text(displayGroupName)
                        .font(MindMapTheme.Typography.section)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .padding(.leading, 2)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(MindMapTheme.Metrics.minimumHitTarget),
                                                                spacing: MindMapTheme.Spacing.xxs, alignment: .leading),
                                             count: cols),
                              alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                        ForEach(group.markers) { marker in
                            MarkerTile(marker: marker, selected: MarkerCatalog.contains(marker.id, in: selection)) {
                                selection = MarkerCatalog.toggled(marker.id, in: selection)
                                onPickMarker?(marker.id)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(displayGroupName)
                .snapshotGeometry("marker.group." + group.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .snapshotGeometry("marker.grid")
    }
}

// MARK: - Stickers & Illustrations Catalog

public struct StickerDescriptor: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let category: String
    public let symbol: String
    public let bgHex: UInt32
    public let fgHex: UInt32
}

public enum StickerCatalog {
    public static let all: [StickerDescriptor] = [
        // Business
        .init(id: "sticker-rocket", name: "Launch", category: "Business", symbol: "paperplane.fill", bgHex: 0xFFEDE9, fgHex: 0xE64833),
        .init(id: "sticker-chart", name: "Growth", category: "Business", symbol: "chart.line.uptrend.xyaxis", bgHex: 0xE8F7EF, fgHex: 0x16A34A),
        .init(id: "sticker-target", name: "Target", category: "Business", symbol: "target", bgHex: 0xEBF3FF, fgHex: 0x2B7DE9),
        .init(id: "sticker-briefcase", name: "Strategy", category: "Business", symbol: "briefcase.fill", bgHex: 0xF3EEFF, fgHex: 0x7C3AED),
        // Productivity
        .init(id: "sticker-lightbulb", name: "Idea", category: "Productivity", symbol: "lightbulb.fill", bgHex: 0xFFF7E0, fgHex: 0xD97706),
        .init(id: "sticker-checklist", name: "Checklist", category: "Productivity", symbol: "checklist", bgHex: 0xE8F7EF, fgHex: 0x059669),
        .init(id: "sticker-clock", name: "Deadline", category: "Productivity", symbol: "clock.fill", bgHex: 0xFFEDE9, fgHex: 0xDC2626),
        .init(id: "sticker-bolt", name: "Sprint", category: "Productivity", symbol: "bolt.fill", bgHex: 0xFFF7E0, fgHex: 0xEA580C),
        // Education
        .init(id: "sticker-book", name: "Study", category: "Education", symbol: "book.fill", bgHex: 0xEBF3FF, fgHex: 0x2563EB),
        .init(id: "sticker-gradcap", name: "Graduate", category: "Education", symbol: "graduationcap.fill", bgHex: 0xF3EEFF, fgHex: 0x6D28D9),
        .init(id: "sticker-atom", name: "Science", category: "Education", symbol: "atom", bgHex: 0xE6F8FA, fgHex: 0x0891B2),
        .init(id: "sticker-pencil", name: "Draft", category: "Education", symbol: "pencil.and.outline", bgHex: 0xFDF2F8, fgHex: 0xDB2777),
        // Emotions
        .init(id: "sticker-thumbsup", name: "Approved", category: "Emotions", symbol: "hand.thumbsup.fill", bgHex: 0xE8F7EF, fgHex: 0x16A34A),
        .init(id: "sticker-heart", name: "Favorite", category: "Emotions", symbol: "heart.fill", bgHex: 0xFFEBF0, fgHex: 0xE11D48),
        .init(id: "sticker-fire", name: "Hot", category: "Emotions", symbol: "flame.fill", bgHex: 0xFFF1E6, fgHex: 0xEA580C),
        .init(id: "sticker-sparkles", name: "Magic", category: "Emotions", symbol: "sparkles", bgHex: 0xF3EEFF, fgHex: 0x8B5CF6),
        // Badges
        .init(id: "sticker-trophy", name: "Winner", category: "Badges", symbol: "trophy.fill", bgHex: 0xFFF7E0, fgHex: 0xCA8A04),
        .init(id: "sticker-crown", name: "Top", category: "Badges", symbol: "crown.fill", bgHex: 0xFFF7E0, fgHex: 0xD97706),
        .init(id: "sticker-shield", name: "Secure", category: "Badges", symbol: "checkmark.shield.fill", bgHex: 0xEBF3FF, fgHex: 0x2B7DE9),
        .init(id: "sticker-megaphone", name: "Announce", category: "Badges", symbol: "megaphone.fill", bgHex: 0xFFEDE9, fgHex: 0xE64833),
        // Arrows
        .init(id: "sticker-next", name: "Forward", category: "Arrows", symbol: "arrow.right.circle.fill", bgHex: 0xEBF3FF, fgHex: 0x2B7DE9),
        .init(id: "sticker-cycle", name: "Iterate", category: "Arrows", symbol: "arrow.triangle.2.circlepath", bgHex: 0xE6F8FA, fgHex: 0x0891B2),
        .init(id: "sticker-branch", name: "Split", category: "Arrows", symbol: "arrow.triangle.branch", bgHex: 0xF3EEFF, fgHex: 0x7C3AED),
        .init(id: "sticker-pin", name: "Pinned", category: "Arrows", symbol: "pin.fill", bgHex: 0xFFEDE9, fgHex: 0xDC2626)
    ]

    public static let categories = ["Business", "Productivity", "Education", "Emotions", "Badges", "Arrows"]

    public static func descriptor(for id: String) -> StickerDescriptor? {
        all.first { $0.id == id }
    }

    public static func localizedCategory(_ category: String, chinese: Bool) -> String {
        guard chinese else { return category }
        switch category {
        case "Business": return "商务"
        case "Productivity": return "效率"
        case "Education": return "学习"
        case "Emotions": return "情绪"
        case "Badges": return "徽章"
        case "Arrows": return "流程"
        default: return category
        }
    }

    public static func localizedName(for id: String, fallback: String, chinese: Bool) -> String {
        guard chinese else { return fallback }
        switch id {
        case "sticker-rocket": return "启动"
        case "sticker-chart": return "增长"
        case "sticker-target": return "目标"
        case "sticker-briefcase": return "战略"
        case "sticker-lightbulb": return "灵感"
        case "sticker-checklist": return "清单"
        case "sticker-clock": return "截止"
        case "sticker-bolt": return "冲刺"
        case "sticker-book": return "学习"
        case "sticker-gradcap": return "毕业"
        case "sticker-atom": return "科学"
        case "sticker-pencil": return "草稿"
        case "sticker-thumbsup": return "认可"
        case "sticker-heart": return "喜爱"
        case "sticker-fire": return "热门"
        case "sticker-sparkles": return "创意"
        case "sticker-trophy": return "优胜"
        case "sticker-crown": return "最佳"
        case "sticker-shield": return "安全"
        case "sticker-megaphone": return "公告"
        case "sticker-next": return "前进"
        case "sticker-cycle": return "迭代"
        case "sticker-branch": return "分支"
        case "sticker-pin": return "置顶"
        default: return fallback
        }
    }
}

public struct StickerGlyph: View {
    public let sticker: StickerDescriptor
    public var size: CGFloat
    public var darkMode: Bool?
    @Environment(\.colorScheme) private var colorScheme

    public init(_ sticker: StickerDescriptor, size: CGFloat = 40, darkMode: Bool? = nil) {
        self.sticker = sticker
        self.size = size
        self.darkMode = darkMode
    }

    private var isDark: Bool {
        darkMode ?? (colorScheme == .dark)
    }

    public var body: some View {
        let artwork: StickerArtwork = isDark ? .interfaceDark : .interfaceLight
        Canvas { context, canvasSize in
            context.withCGContext { cg in
                artwork.draw(sticker.id, in: CGRect(origin: .zero, size: canvasSize), context: cg)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(sticker.name)
    }
}

@MainActor
public struct StickerPickerView: View {
    let selectedStickerID: String?
    let searchQuery: String
    let onSelect: (String?) -> Void
    @Environment(\.mindMapLocalizedChinese) private var zh

    public init(selectedStickerID: String?, searchQuery: String = "", onSelect: @escaping (String?) -> Void) {
        self.selectedStickerID = selectedStickerID
        self.searchQuery = searchQuery
        self.onSelect = onSelect
    }

    public var body: some View {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            ForEach(StickerCatalog.categories, id: \.self) { category in
                let zhCategory = StickerCatalog.localizedCategory(category, chinese: true)
                let items = StickerCatalog.all.filter { item in
                    guard item.category == category else { return false }
                    if q.isEmpty { return true }
                    let zhName = StickerCatalog.localizedName(for: item.id, fallback: item.name, chinese: true)
                    return item.name.localizedCaseInsensitiveContains(q)
                        || zhName.localizedCaseInsensitiveContains(q)
                        || item.category.localizedCaseInsensitiveContains(q)
                        || zhCategory.localizedCaseInsensitiveContains(q)
                }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                        Text(StickerCatalog.localizedCategory(category, chinese: zh))
                            .font(MindMapTheme.Typography.section)
                            .foregroundStyle(MindMapTheme.secondaryText)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                            ForEach(items) { item in
                                StickerTile(
                                    item: item,
                                    selected: selectedStickerID == item.id,
                                    localizedChinese: zh
                                ) {
                                    onSelect(selectedStickerID == item.id ? nil : item.id)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@MainActor
private struct StickerTile: View {
    let item: StickerDescriptor
    let selected: Bool
    let localizedChinese: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    private var motionDisabled: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        let displayName = StickerCatalog.localizedName(for: item.id, fallback: item.name, chinese: localizedChinese)
        Button(action: action) {
            VStack(spacing: 3) {
                StickerGlyph(item, size: 38)
                    .scaleEffect(hovered && !motionDisabled ? 1.06 : 1.0)
                Text(displayName)
                    .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? surface.selection : surface.secondaryText)
                    .lineLimit(1)
            }
            .padding(4)
            .frame(maxWidth: .infinity)
            .background(
                selected ? surface.selection.opacity(colorScheme == .dark ? 0.24 : 0.14)
                : hovered ? surface.hoverFill : .clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        selected ? surface.selection : (hovered ? surface.border.opacity(0.8) : .clear),
                        lineWidth: selected ? 1.5 : 1
                    )
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Circle()
                        .fill(surface.selection)
                        .frame(width: 6, height: 6)
                        .overlay {
                            Circle().strokeBorder(surface.panel, lineWidth: 1)
                        }
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(MindMapPressStyle())
        .mindMapPointingHand()
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: hovered)
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: selected)
        .help(displayName)
        .accessibilityLabel(displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
struct MarkerTile: View {
    let marker: MarkerDescriptor
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    private var motionDisabled: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        let displayName = MarkerCatalog.localizedName(for: marker.id, chinese: zh)
        let selectionFill = surface.selection.opacity(colorScheme == .dark ? 0.26 : 0.16)
        Button(action: action) {
            ZStack {
                MarkerGlyph(marker.id, size: MindMapTheme.Metrics.marker)
                    .scaleEffect(hovered && enabled && !motionDisabled ? 1.08 : 1.0)
            }
            .frame(width: MindMapTheme.Metrics.minimumHitTarget, height: MindMapTheme.Metrics.minimumHitTarget)
            .background(
                selected ? selectionFill
                : (hovered && enabled ? surface.hoverFill : .clear),
                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(
                        selected ? surface.selection
                        : (hovered && enabled ? surface.border.opacity(0.85) : .clear),
                        lineWidth: selected ? 1.5 : 1
                    )
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Circle()
                        .fill(surface.selection)
                        .frame(width: 6, height: 6)
                        .overlay {
                            Circle().strokeBorder(surface.panel, lineWidth: 1)
                        }
                        .padding(2.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MindMapPressStyle())
        .mindMapPointingHand()
        .onHover { hovered = $0 && enabled }
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { hovered = false }
        }
        .onDisappear { hovered = false }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: hovered)
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: selected)
        .transaction { transaction in
            if motionDisabled {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .help(displayName)
        .accessibilityLabel(displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .snapshotGeometry("marker.tile." + marker.id)
    }
}
