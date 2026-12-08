import Foundation
import CoreGraphics
import ImageIO
import MindMapCore

typealias JSONObject = [String: JSONValue]

extension JSONValue {
    var dict: JSONObject? { if case .object(let v) = self { return v }; return nil }
    var list: [JSONValue]? { if case .array(let v) = self { return v }; return nil }
    var str: String? { if case .string(let v) = self { return v }; return nil }
    var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    var num: Double? {
        if case .number(let v) = self { return v }
        if case .string(let v) = self { return Double(v.replacingOccurrences(of: "pt", with: "")) }
        return nil
    }
    var point: CGPoint? {
        guard let d = dict, let x = d["x"]?.num, let y = d["y"]?.num, x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }
    static func point(_ p: CGPoint) -> JSONValue { .object(["x": .number(p.x), "y": .number(p.y)]) }
}

/// Update only the Cartesian fields we model. Imported coordinates may also
/// carry vendor metadata or use a string representation that should survive a
/// no-op save. Clearing a modeled point must not resurrect it through extras.
func archiveCoordinate(_ point: CGPoint?, preserving original: JSONValue?) -> JSONValue? {
    guard let point else {
        guard original?.point != nil, var fields = original?.dict else { return original }
        fields.removeValue(forKey: "x")
        fields.removeValue(forKey: "y")
        return fields.isEmpty ? nil : .object(fields)
    }
    var fields = original?.dict ?? [:]
    if fields["x"]?.num != Double(point.x) { fields["x"] = .number(Double(point.x)) }
    if fields["y"]?.num != Double(point.y) { fields["y"] = .number(Double(point.y)) }
    return .object(fields)
}

func value<T: Encodable>(_ item: T) -> JSONValue? {
    guard let data = try? JSONEncoder().encode(item) else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: data)
}
func decoded<T: Decodable>(_ type: T.Type, _ item: JSONValue?) -> T? {
    guard let item, let data = try? JSONEncoder().encode(item) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}
// Native style strings vary across mind-map generations. Normalize known
// values while retaining unrecognized vendor attributes in topic.extras.
func nativeOpacity(_ value: JSONValue?) -> Double? {
    let number: Double?
    if let str = value?.str?.trimmingCharacters(in:.whitespacesAndNewlines), str.hasSuffix("%") {
        number = Double(str.dropLast()).map { $0/100 }
    } else { number = value?.num }
    return number.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
}
func nativeBorderDash(_ value: JSONValue?) -> String? {
    switch value?.str?.lowercased() {
    case "solid", "none": "solid"
    case "dash", "dashed": "dashed"
    case "dot", "dotted": "dotted"
    default: nil
    }
}
func nativeBoundaryLineStyle(_ value: JSONValue?) -> String? {
    switch value?.str?.lowercased() {
    case "solid": "solid"
    case "dash", "dashed": "dashed"
    case "dot", "dotted": "dotted"
    default: nil
    }
}
func nativeWeight(_ value: JSONValue?) -> Bool? {
    switch value?.str?.lowercased() {
    case "bold", "bolder": true
    case "normal", "regular": false
    default: value?.num.flatMap { $0 >= 100 && $0 <= 900 ? $0 >= 600 : nil }
    }
}
func nativeItalic(_ value: JSONValue?) -> Bool? {
    switch value?.str?.lowercased() {
    case "italic", "oblique": true
    case "normal": false
    default: nil
    }
}
func nativeAlignment(_ value: JSONValue?) -> String? {
    switch value?.str?.lowercased() {
    case "left", "start": "left"
    case "right", "end": "right"
    case "center", "centre": "center"
    default: nil
    }
}
func decorationTokens(_ value: JSONValue?) -> [String] {
    value?.str?.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) ?? []
}
func nativeDecoration(_ value: JSONValue?, token: String) -> Bool? {
    let tokens = decorationTokens(value).map { $0.lowercased() }
    if tokens.contains(token) || (token == "line-through" && tokens.contains("strikethrough")) { return true }
    return tokens.contains("none") || tokens.contains("underline") || tokens.contains("line-through") || tokens.contains("strikethrough") ? false : nil
}
func objectList(_ v: JSONValue?) -> [JSONObject] { v?.list?.compactMap(\.dict) ?? [] }
func jsonList(_ v: [JSONObject]) -> JSONValue? { v.isEmpty ? nil : .array(v.map(JSONValue.object)) }

/// Plain notes, including an explicitly empty value, outrank HTML. Reader and
/// writer use one projection so an unchanged HTML-only note keeps its markup.
func archiveNoteText(_ value: JSONValue?) -> String {
    if let plain = value?.dict?["plain"]?.dict?["content"]?.str ?? value?.str { return plain }
    guard let html = value?.dict?["html"]?.dict?["content"]?.str
        ?? value?.dict?["html"]?.str else { return "" }
    return ArchiveNotes.plainText(fromHTML: html)
}

/// Resolve only archive entries already loaded in memory. Keep the exact entry
/// name so percent-encoded references and literal percent signs both round-trip.
func archiveResourcePath(_ source: String, resources: [String: Data]) -> String? {
    let path = source.hasPrefix("xap:") ? String(source.dropFirst(4)) : source
    let relative = String(path.drop(while: { $0 == "/" }))
    for candidate in [path, relative] {
        if resources[candidate] != nil { return candidate }
        if let decoded = candidate.removingPercentEncoding, resources[decoded] != nil { return decoded }
    }
    return nil
}

/// Inspect encoded dimensions without creating a decoded pixel buffer. EXIF
/// orientations 5...8 exchange the display axes, including mirrored variants.
func archiveImageIntrinsicSize(_ data: Data) -> CGSize? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
          let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
          let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue,
          width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
    let orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
    return (5...8).contains(orientation)
        ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
}

func archiveID(_ id: String?) -> UUID {
    guard let id, !id.isEmpty else { return UUID() }
    if let uuid = UUID(uuidString: id) { return uuid }
    // Two deterministic FNV-1a hashes retain a stable internal identity for mind-map's non-UUID IDs.
    var a: UInt64 = 0xcbf29ce484222325, b: UInt64 = 0x84222325cbf29ce4
    for byte in id.utf8 { a = (a ^ UInt64(byte)) &* 0x100000001b3; b = (b ^ UInt64(byte)) &* 0x100000001b3 }
    let bytes = (0..<8).map { UInt8(truncatingIfNeeded: a >> ($0 * 8)) } + (0..<8).map { UInt8(truncatingIfNeeded: b >> ($0 * 8)) }
    return UUID(uuid: (bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5],bytes[6],bytes[7],bytes[8],bytes[9],bytes[10],bytes[11],bytes[12],bytes[13],bytes[14],bytes[15]))
}
func retainedID(_ id: String?, _ uuid: UUID) -> String? {
    guard let id, !id.isEmpty, id != uuid.uuidString else { return nil }; return id
}

extension Skeleton {
    static func xmind(_ name: String?) -> Skeleton? {
        guard let name else { return nil }
        switch name {
        case "org.xmind.ui.map", "org.xmind.ui.map.unbalanced", "org.xmind.ui.map.balanced", "org.xmind.ui.map.floating": return .mindmap
        case "org.xmind.ui.map.clockwise", "org.xmind.ui.map.floating.clockwise": return .clockwise
        case "org.xmind.ui.map.anticlockwise", "org.xmind.ui.map.counterclockwise", "org.xmind.ui.map.floating.anticlockwise": return .counterclockwise
        case "org.xmind.ui.map.left": return .left
        case "org.xmind.ui.map.right": return .right
        case "org.xmind.ui.logic.left", "org.xmind.ui.logic-chart.left": return .logicLeft
        case "org.xmind.ui.logic.right", "org.xmind.ui.logic-chart.right": return .logic
        case "org.xmind.ui.brace.right": return .bracket
        case "org.xmind.ui.brace.left": return .bracketLeft
        case "org.xmind.ui.org-chart.down": return .organization
        case "org.xmind.ui.org-chart.up": return .organizationUp
        case "org.xmind.ui.tree.right": return .tree
        case "org.xmind.ui.tree.left": return .treeLeft
        case "org.xmind.ui.timeline.horizontal": return .timelineHorizontal
        case "org.xmind.ui.timeline.horizontal.up": return .timelineHorizontalUp
        case "org.xmind.ui.timeline.horizontal.down": return .timelineHorizontalDown
        case "org.xmind.ui.timeline.vertical": return .timelineVertical
        case "org.xmind.ui.fishbone.leftHeaded": return .fishboneLeft
        case "org.xmind.ui.fishbone.rightHeaded": return .fishboneRight
        case "org.xmind.ui.matrix", "org.xmind.ui.matrix.row", "org.xmind.ui.spreadsheet": return .matrix
        case "org.xmind.ui.matrix.column", "org.xmind.ui.spreadsheet.column": return .matrixColumn
        case "org.xmind.ui.tree-table", "org.xmind.ui.tree-table.right", "org.xmind.ui.tree-table.horizontal", "org.xmind.ui.treeTable": return .treeTable
        case "org.xmind.ui.tree-table.down", "org.xmind.ui.tree-table.vertical", "org.xmind.ui.treeTable.vertical": return .treeTableVertical
        default: return Skeleton(rawValue: name)
        }
    }
    var xmindName: String {
        switch self {
        case .mindmap: "org.xmind.ui.map.unbalanced"
        case .clockwise: "org.xmind.ui.map.clockwise"
        case .counterclockwise: "org.xmind.ui.map.anticlockwise"
        case .left: "org.xmind.ui.map.left"
        case .right: "org.xmind.ui.map.right"
        case .logic: "org.xmind.ui.logic.right"
        case .logicLeft: "org.xmind.ui.logic.left"
        case .bracket: "org.xmind.ui.brace.right"
        case .bracketLeft: "org.xmind.ui.brace.left"
        case .organization: "org.xmind.ui.org-chart.down"
        case .organizationUp: "org.xmind.ui.org-chart.up"
        case .tree: "org.xmind.ui.tree.right"
        case .treeLeft: "org.xmind.ui.tree.left"
        case .timelineHorizontal: "org.xmind.ui.timeline.horizontal"
        case .timelineHorizontalUp: "org.xmind.ui.timeline.horizontal.up"
        case .timelineHorizontalDown: "org.xmind.ui.timeline.horizontal.down"
        case .timelineVertical: "org.xmind.ui.timeline.vertical"
        case .fishboneLeft: "org.xmind.ui.fishbone.leftHeaded"
        case .fishboneRight: "org.xmind.ui.fishbone.rightHeaded"
        case .matrix: "org.xmind.ui.spreadsheet"
        case .matrixColumn: "org.xmind.ui.spreadsheet.column"
        case .treeTable: "org.xmind.ui.tree-table"
        case .treeTableVertical: "org.xmind.ui.tree-table.vertical"
        }
    }
}

func nativeFiniteNumber(_ value: JSONValue?) -> Double? {
    value?.num.flatMap { $0.isFinite ? $0 : nil }
}

func nativeBorderWidth(_ value: JSONValue?) -> Double? {
    nativeFiniteNumber(value).flatMap { (0...12).contains($0) ? $0 : nil }
}

func nativeShape(_ value: JSONValue?) -> String? {
    guard let shape = value?.str else { return nil }
    let name = shape.split(separator: ".").last.map(String.init) ?? shape
    return name == "roundedRect" ? "rounded" : (name == "rect" ? "rectangle" : name)
}

func nativeLineStyle(_ value: JSONValue?) -> String? {
    guard let line = value?.str else { return nil }
    return line.split(separator: ".").last.map(String.init) ?? line
}

/// Share one native projection between imports, baseline comparisons, and
/// writer recognition. Unknown values remain available in the original JSON.
func nativeTopicStyle(_ props: JSONObject) -> TopicStyle {
    var style = TopicStyle()
    style.shape = nativeShape(props["shape-class"]) ?? style.shape
    style.fill = props["svg:fill"]?.str
    style.border = props["border-line-color"]?.str
    style.textColor = props["fo:color"]?.str
    style.fontSize = nativeFiniteNumber(props["fo:font-size"])
    style.fontName = props["fo:font-family"]?.str
    style.lineWidth = nativeFiniteNumber(props["line-width"]) ?? style.lineWidth
    style.lineStyle = nativeLineStyle(props["line-class"]) ?? style.lineStyle
    style.fillOpacity = nativeOpacity(props["svg:fill-opacity"])
    style.borderWidth = nativeBorderWidth(props["border-line-width"])
    style.borderDash = nativeBorderDash(props["border-line-pattern"])
    style.bold = nativeWeight(props["fo:font-weight"])
    style.italic = nativeItalic(props["fo:font-style"])
    style.underline = nativeDecoration(props["fo:text-decoration"], token: "underline")
    style.strikethrough = nativeDecoration(props["fo:text-decoration"], token: "line-through")
    style.textAlignment = nativeAlignment(props["fo:text-align"])
    style.branchColor = props["line-color"]?.str
    style.branchDash = nativeBorderDash(props["line-pattern"])
    style.textCase = nativeTextCase(props["fo:text-transform"])
    style.fixedWidth = nativeFiniteNumber(props["svg:width"]) ?? nativeFiniteNumber(props["topic-width"])
    return style
}

func nativeTextCase(_ value: JSONValue?) -> String? {
    switch value?.str?.lowercased() {
    case "uppercase": "uppercase"
    case "lowercase": "lowercase"
    case "capitalize": "capitalize"
    case "none": "none"
    default: nil
    }
}

func nativeBoundaryShape(_ value: JSONValue?) -> String? {
    guard let raw = value?.str else { return nil }
    let name = raw.split(separator: ".").last.map(String.init) ?? raw
    return Boundary.canonicalShape(name)
}

func nativeSummaryShape(_ value: JSONValue?) -> String? {
    guard let raw = value?.str else { return nil }
    let name = raw.split(separator: ".").last.map(String.init) ?? raw
    return Summary.canonicalBraceShape(name)
}

func nativeArrowStyle(_ value: JSONValue?) -> String? {
    guard let raw = value?.str else { return nil }
    let name = raw.split(separator: ".").last.map(String.init) ?? raw
    switch name.lowercased() {
    case "none": return "none"
    case "normal", "arrow", "triangle": return "arrow"
    case "open", "spearhead": return "open"
    case "dot", "circle": return "dot"
    case "diamond": return "diamond"
    case "square": return "square"
    default: return name.isEmpty ? nil : name.lowercased()
    }
}

func nativeRelationshipShape(_ value: JSONValue?) -> String? {
    guard let raw = value?.str else { return nil }
    let name = raw.split(separator: ".").last.map(String.init) ?? raw
    switch name.lowercased() {
    case "curved", "curve": return "curve"
    case "straight", "line": return "straight"
    case "angled", "elbow", "zigzag": return "elbow"
    default: return name.isEmpty ? nil : name.lowercased()
    }
}

// MARK: - native mind-map Theme Object Parsing

struct ParsedOfficialTheme {
    let themeID: String
    let background: String?
    let multiLineColors: [String]
}

func parseOfficialSheetTheme(_ themeObj: JSONObject) -> ParsedOfficialTheme {
    let mapProps = themeObj["map"]?.dict?["properties"]?.dict ?? [:]
    let centralProps = themeObj["centralTopic"]?.dict?["properties"]?.dict ?? [:]
    let background = mapProps["svg:fill"]?.str ?? themeObj["background"]?.str
    let rootFill = centralProps["svg:fill"]?.str

    var multiLineColors: [String] = []
    if let raw = themeObj["multiLineColors"]?.str ?? mapProps["multi-line-colors"]?.str {
        multiLineColors = raw
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
            .filter { $0.hasPrefix("#") && ($0.count == 7 || $0.count == 4) }
    } else if let list = themeObj["multiLineColors"]?.list {
        multiLineColors = list.compactMap(\.str).filter { $0.hasPrefix("#") }
    }

    // 1. Direct name/id match
    for candidate in [themeObj["name"]?.str, themeObj["id"]?.str].compactMap({ $0 }) {
        if let exact = ThemePalette.named(candidate) {
            return ParsedOfficialTheme(themeID: exact.id, background: background, multiLineColors: multiLineColors)
        }
    }

    // 2. Closest palette match by canvas luminance + RGB distance (canvas & root)
    func parseRGB(_ hex: String?) -> (r: Double, g: Double, b: Double)? {
        guard let hex else { return nil }
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        let expanded = cleaned.count == 3 ? cleaned.map { "\($0)\($0)" }.joined() : cleaned
        guard expanded.count == 6, let val = UInt32(expanded, radix: 16) else { return nil }
        return (Double((val >> 16) & 0xFF) / 255.0,
                Double((val >> 8) & 0xFF) / 255.0,
                Double(val & 0xFF) / 255.0)
    }
    func distSq(_ a: (r: Double, g: Double, b: Double), _ b: (r: Double, g: Double, b: Double)) -> Double {
        let dr = a.r - b.r, dg = a.g - b.g, db = a.b - b.b
        return dr * dr + dg * dg + db * db
    }

    let bgRGB = parseRGB(background)
    let rootRGB = parseRGB(rootFill)
    let isDarkCanvas = bgRGB.map { 0.299 * $0.r + 0.587 * $0.g + 0.114 * $0.b < 0.42 }

    var best = ThemePalette.all[0]
    var bestScore = Double.greatestFiniteMagnitude
    for palette in ThemePalette.all {
        var score = 0.0
        if let isDarkCanvas, palette.isDark != isDarkCanvas { score += 5.0 }
        if let bgRGB, let pBg = parseRGB(palette.canvas) { score += distSq(bgRGB, pBg) * 2.5 }
        if let rootRGB, let pRoot = parseRGB(palette.root) { score += distSq(rootRGB, pRoot) * 1.5 }
        if let firstBranch = parseRGB(multiLineColors.first),
           let pBranch = parseRGB(palette.branches.first) {
            score += distSq(firstBranch, pBranch) * 0.5
        }
        if score < bestScore {
            bestScore = score
            best = palette
        }
    }
    return ParsedOfficialTheme(themeID: best.id, background: background, multiLineColors: multiLineColors)
}

// MARK: - native mind-map Extensions (MathJax Equations & Tasks)

private let mathJaxProvider = "org.xmind.ui.mathjax"
private let taskProvider = "org.xmind.ui.task"
private let todoProvider = "org.xmind.ui.todo"

func readMathJaxExtension(_ raw: JSONObject) -> String? {
    for ext in objectList(raw["extensions"]) where ext["provider"]?.str == mathJaxProvider {
        if let text = ext["content"]?.str, !text.isEmpty { return text }
        if let text = ext["content"]?.dict?["content"]?.str, !text.isEmpty { return text }
        if let items = ext["content"]?.list {
            for item in items {
                if let text = item.dict?["content"]?.str, !text.isEmpty { return text }
                if let text = item.str, !text.isEmpty { return text }
            }
        }
    }
    return nil
}

func writeMathJaxExtension(_ equation: String?, into raw: inout JSONObject) {
    var list = raw["extensions"]?.list ?? []
    let existingIndex = list.firstIndex { $0.dict?["provider"]?.str == mathJaxProvider }
    if let equation, !equation.isEmpty {
        let entry: JSONValue = .object([
            "provider": .string(mathJaxProvider),
            "content": .array([.object(["name": .string("mathjax"), "content": .string(equation)])])
        ])
        if let idx = existingIndex { list[idx] = entry }
        else { list.append(entry) }
        raw["extensions"] = .array(list)
    } else if let idx = existingIndex {
        list.remove(at: idx)
        raw["extensions"] = list.isEmpty ? nil : .array(list)
    }
}

func readTaskExtension(_ raw: JSONObject) -> TaskInfo? {
    func progressFromStatus(_ status: String) -> Int {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "done", "checked", "completed", "true": return 100
        default: return 0
        }
    }
    for ext in objectList(raw["extensions"]) {
        let provider = ext["provider"]?.str ?? ""
        if provider == taskProvider || provider == todoProvider {
            var info = TaskInfo()
            if let scalar = ext["content"]?.str, !scalar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                info.progress = progressFromStatus(scalar)
                return info
            }
            if let done = ext["content"]?.bool {
                info.progress = done ? 100 : 0
                return info
            }
            let content = ext["content"]?.dict ?? [:]
            if let pct = content["progress"]?.num {
                info.progress = max(0, min(100, Int(pct.rounded())))
            } else if let status = content["status"]?.str {
                info.progress = progressFromStatus(status)
            } else if let done = content["done"]?.bool {
                info.progress = done ? 100 : 0
            }
            info.start = content["start"]?.str ?? content["startDate"]?.str
            info.due = content["due"]?.str ?? content["end"]?.str ?? content["dueDate"]?.str
            info.assignee = content["assignee"]?.str ?? ""
            return info
        }
    }
    if let scalar = raw["todo"]?.str, !scalar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        var info = TaskInfo()
        info.progress = progressFromStatus(scalar)
        return info
    }
    if let done = raw["todo"]?.bool {
        var info = TaskInfo()
        info.progress = done ? 100 : 0
        return info
    }
    if let todo = raw["todo"]?.dict {
        var info = TaskInfo()
        if let status = todo["status"]?.str {
            info.progress = progressFromStatus(status)
        } else if let pct = todo["progress"]?.num {
            info.progress = max(0, min(100, Int(pct.rounded())))
        } else if let done = todo["done"]?.bool {
            info.progress = done ? 100 : 0
        }
        info.start = todo["start"]?.str
        info.due = todo["due"]?.str ?? todo["end"]?.str
        info.assignee = todo["assignee"]?.str ?? ""
        return info
    }
    return nil
}

func writeTaskExtension(_ task: TaskInfo?, into raw: inout JSONObject) {
    var list = raw["extensions"]?.list ?? []
    let hadTodoEntry = list.contains {
        let p = $0.dict?["provider"]?.str
        return p == taskProvider || p == todoProvider
    }
    if let task {
        var content: JSONObject = [
            "progress": .number(Double(max(0, min(100, task.progress)))),
            "status": .string(task.progress >= 100 ? "done" : "todo")
        ]
        if let start = task.start, !start.isEmpty { content["start"] = .string(start) }
        if let due = task.due, !due.isEmpty { content["due"] = .string(due); content["end"] = .string(due) }
        if !task.assignee.isEmpty { content["assignee"] = .string(task.assignee) }
        let entry: JSONValue = .object([
            "provider": .string(taskProvider),
            "content": .object(content)
        ])
        list.removeAll { $0.dict?["provider"]?.str == todoProvider }
        if let idx = list.firstIndex(where: { $0.dict?["provider"]?.str == taskProvider }) {
            list[idx] = entry
        } else {
            list.append(entry)
        }
        raw["extensions"] = .array(list)
        raw["todo"] = nil
    } else {
        if hadTodoEntry {
            list.removeAll {
                let p = $0.dict?["provider"]?.str
                return p == taskProvider || p == todoProvider
            }
            raw["extensions"] = list.isEmpty ? nil : .array(list)
        }
        raw["todo"] = nil
    }
}

enum ArchiveNativeBaseline {
    static let topicKeys: Set<String> = [
        "shape-class", "svg:fill", "border-line-color", "fo:color",
        "fo:font-size", "fo:font-family", "line-width", "line-class",
        "svg:fill-opacity", "border-line-width", "border-line-pattern",
        "fo:font-weight", "fo:font-style", "fo:text-decoration", "fo:text-align",
        "line-color", "fo:text-transform", "svg:width", "topic-width", "line-pattern"
    ]

    static func read(_ app: JSONObject) -> JSONObject? {
        guard let baseline = app["nativeBaseline"]?.dict,
              baseline["version"]?.num == 1 else { return nil }
        return baseline
    }

    static func rebase(_ style: inout TopicStyle, previous: JSONObject, current: JSONObject) {
        let before = nativeTopicStyle(previous), after = nativeTopicStyle(current)
        func adopt<T: Equatable>(_ key: WritableKeyPath<TopicStyle, T>) {
            if before[keyPath: key] != after[keyPath: key] {
                style[keyPath: key] = after[keyPath: key]
            }
        }
        adopt(\.shape); adopt(\.fill); adopt(\.border); adopt(\.textColor)
        adopt(\.fontSize); adopt(\.fontName); adopt(\.lineWidth); adopt(\.lineStyle)
        adopt(\.fillOpacity); adopt(\.borderWidth); adopt(\.borderDash)
        adopt(\.bold); adopt(\.italic); adopt(\.underline); adopt(\.strikethrough)
        adopt(\.textAlignment); adopt(\.branchColor); adopt(\.branchDash)
        adopt(\.textCase); adopt(\.fixedWidth)
    }

    static func structureChanged(_ raw: JSONObject) -> Bool {
        guard let baseline = read(raw["aexus"]?.dict ?? [:]),
              let previous = baseline["structureClass"] else { return false }
        let current = raw["structureClass"] ?? .null
        let before = Skeleton.xmind(previous.str), after = Skeleton.xmind(current.str)
        // Equivalent native aliases do not erase an explicit root override.
        if before != nil || after != nil { return before != after }
        return previous != current
    }

    static func emittedIDs(_ key: String, in baseline: JSONObject?) -> Set<UUID>? {
        guard let values = baseline?[key]?.list else { return nil }
        var ids: Set<UUID> = []
        for value in values {
            guard let text = value.str, let id = UUID(uuidString: text) else { return nil }
            ids.insert(id)
        }
        return ids
    }

    static func groups<Group: Identifiable>(
        _ saved: [Group]?, native: [Group], emitted: Set<UUID>?,
        merge: (Group, Group) -> Group
    ) -> [Group] where Group.ID == UUID {
        guard let saved else { return native }
        guard let emitted else { return saved }
        let current = Dictionary(native.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<UUID> = []
        var result: [Group] = []
        for group in saved {
            seen.insert(group.id)
            if let updated = current[group.id] { result.append(merge(group, updated)) }
            else if !emitted.contains(group.id) { result.append(group) }
        }
        for group in native where seen.insert(group.id).inserted { result.append(group) }
        return result
    }
}
