import Foundation
import CoreFoundation
import Darwin

// MARK: - ANSI Terminal Styling & CJK-Aware Structured Output Formatter

public enum MarginANSI: String {
    case reset = "\u{001B}[0m"
    case bold = "\u{001B}[1m"
    case dim = "\u{001B}[2m"
    case italic = "\u{001B}[3m"
    case red = "\u{001B}[31m"
    case green = "\u{001B}[32m"
    case yellow = "\u{001B}[33m"
    case blue = "\u{001B}[34m"
    case magenta = "\u{001B}[35m"
    case cyan = "\u{001B}[36m"
    case gray = "\u{001B}[90m"
    case brightRed = "\u{001B}[91m"
    case brightGreen = "\u{001B}[92m"
    case brightYellow = "\u{001B}[93m"
    case brightBlue = "\u{001B}[94m"
    case brightMagenta = "\u{001B}[95m"
    case brightCyan = "\u{001B}[96m"
}

public struct MarginCLIFormatter: Sendable {
    public let globals: MarginCLIGlobals

    public init(globals: MarginCLIGlobals) {
        self.globals = globals
    }

    public func style(_ text: String, _ codes: MarginANSI...) -> String {
        guard globals.useColor && !codes.isEmpty && !text.isEmpty else { return text }
        let prefix = codes.map(\.rawValue).joined()
        return "\(prefix)\(text)\(MarginANSI.reset.rawValue)"
    }

    public func colorChip(_ index: Int, hex: String? = nil) -> String {
        let label = hex ?? "#\(index)"
        guard globals.useColor else { return "C\(index)" }
        let code: MarginANSI = {
            switch index % 16 {
            case 0, 12: return .brightYellow
            case 1, 13: return .yellow
            case 2: return .brightRed
            case 3, 4: return .brightMagenta
            case 5, 6: return .magenta
            case 7, 8: return .brightBlue
            case 9: return .brightCyan
            case 10, 11: return .brightGreen
            default: return .gray
            }
        }()
        return style("● C\(index)(\(label))", code)
    }

    public func progressBar(ratio: Double, width: Int = 14) -> String {
        let clamped = ratio.isFinite ? min(1.0, max(0.0, ratio)) : 0.0
        let barWidth = max(0, width)
        let filled = Int((clamped * Double(barWidth)).rounded())
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: max(0, barWidth - filled))
        let pct = Int((clamped * 100.0).rounded())
        let styled = clamped >= 1.0 ? style(bar, .green) : (clamped > 0 ? style(bar, .brightCyan) : style(bar, .gray))
        return "\(styled) \(pct)%"
    }

    public static func makeJSONEncoder(pretty: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        var fmt: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty {
            fmt.insert(.prettyPrinted)
        }
        encoder.outputFormatting = fmt
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public func emitJSON<T: Encodable>(_ value: T) throws {
        let pretty = globals.prettyJSON && globals.format != .jsonl
        let data = try Self.makeJSONEncoder(pretty: pretty).encode(value)
        if let text = String(data: data, encoding: .utf8) {
            Swift.print(text)
        }
    }

    public func emitList<T: Encodable>(
        _ items: [T],
        quietIds: [String] = [],
        headers: [String],
        rows: [[String]],
        emptyMessage: String = "No items found.",
        footer: String? = nil
    ) throws {
        switch globals.format {
        case .quiet:
            for id in quietIds where !id.isEmpty {
                Swift.print(id)
            }
        case .json:
            try emitJSON(items)
        case .jsonl:
            let enc = Self.makeJSONEncoder(pretty: false)
            for item in items {
                let data = try enc.encode(item)
                if let line = String(data: data, encoding: .utf8) {
                    Swift.print(line)
                }
            }
        case .yaml:
            let data = try Self.makeJSONEncoder(pretty: false).encode(items)
            let obj = try JSONSerialization.jsonObject(with: data)
            Swift.print(Self.serializeYAML(obj))
        case .table:
            if rows.isEmpty {
                Swift.print(style(emptyMessage, .gray))
                return
            }
            Swift.print(renderTable(headers: headers, rows: rows))
            if let footer, !footer.isEmpty {
                Swift.print(style(footer, .gray))
            }
        }
    }

    public func emitObject<T: Encodable>(
        _ value: T,
        quietId: String = "",
        title: String,
        fields: [(String, String)],
        sections: [(String, String)] = []
    ) throws {
        switch globals.format {
        case .quiet:
            if !quietId.isEmpty {
                Swift.print(quietId)
            }
        case .json:
            try emitJSON(value)
        case .jsonl:
            let data = try Self.makeJSONEncoder(pretty: false).encode(value)
            if let text = String(data: data, encoding: .utf8) {
                Swift.print(text)
            }
        case .yaml:
            let data = try Self.makeJSONEncoder(pretty: false).encode(value)
            let obj = try JSONSerialization.jsonObject(with: data)
            Swift.print(Self.serializeYAML(obj))
        case .table:
            var lines: [String] = []
            lines.append(style(title, .bold, .brightCyan))
            let maxKey = fields.map { Self.displayWidth($0.0) }.max() ?? 10
            for (k, v) in fields {
                let padded = Self.padRight(k, toWidth: maxKey)
                lines.append("  \(style(padded, .gray))  \(v)")
            }
            for (secTitle, secBody) in sections where !secBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("")
                lines.append(style("── \(secTitle) ──", .bold, .cyan))
                lines.append(secBody)
            }
            Swift.print(lines.joined(separator: "\n"))
        }
    }

    public func renderTable(headers: [String], rows: [[String]]) -> String {
        let colCount = headers.count
        let cleanRows: [[String]] = rows.map { row in
            row.map {
                $0.replacingOccurrences(of: "\r\n", with: " ")
                  .replacingOccurrences(of: "\n", with: " ")
                  .replacingOccurrences(of: "\r", with: " ")
            }
        }
        var widths = headers.map { Self.displayWidth($0) }
        for row in cleanRows {
            for c in 0..<min(colCount, row.count) {
                widths[c] = min(68, max(widths[c], Self.displayWidth(row[c])))
            }
        }
        var out: [String] = []
        let headerLine = (0..<colCount).map { c in
            style(Self.padRight(headers[c], toWidth: widths[c]), .bold, .cyan)
        }.joined(separator: "  ")
        let sepLine = (0..<colCount).map { c in
            style(String(repeating: "─", count: widths[c]), .gray)
        }.joined(separator: "  ")
        out.append(headerLine)
        out.append(sepLine)
        for row in cleanRows {
            let line = (0..<colCount).map { c in
                let cell = c < row.count ? row[c] : ""
                let truncated = Self.truncateDisplay(cell, maxWidth: widths[c])
                return c == colCount - 1 ? truncated : Self.padRight(truncated, toWidth: widths[c])
            }.joined(separator: "  ")
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    public static func stripANSI(_ s: String) -> String {
        guard s.contains("\u{001B}[") else { return s }
        var out = ""
        var inEsc = false
        for ch in s {
            if ch == "\u{001B}" {
                inEsc = true
                continue
            }
            if inEsc {
                if ch.isLetter { inEsc = false }
                continue
            }
            out.append(ch)
        }
        return out
    }

    public static func displayWidth(_ raw: String) -> Int {
        let plain = stripANSI(raw)
        var w = 0
        for scalar in plain.unicodeScalars {
            w += isWideScalar(scalar) ? 2 : 1
        }
        return w
    }

    public static func truncateDisplay(_ raw: String, maxWidth: Int) -> String {
        guard displayWidth(raw) > maxWidth else { return raw }
        let plain = stripANSI(raw)
        var out = ""
        var current = 0
        let limit = max(1, maxWidth - 1)
        for ch in plain {
            let cw = ch.unicodeScalars.reduce(0) { $0 + (isWideScalar($1) ? 2 : 1) }
            if current + cw > limit { break }
            out.append(ch)
            current += cw
        }
        return out + "…"
    }

    public static func padRight(_ raw: String, toWidth width: Int) -> String {
        let diff = width - displayWidth(raw)
        guard diff > 0 else { return raw }
        return raw + String(repeating: " ", count: diff)
    }

    private static func isWideScalar(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        return (0x1100...0x115F).contains(v)
            || (0x2E80...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE19).contains(v)
            || (0xFE30...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F300...0x1FAFF).contains(v)
            || (0x20000...0x3FFFD).contains(v)
    }

    public static func serializeYAML(_ value: Any, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        if value is NSNull { return "null" }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return n.stringValue
        }
        if let b = value as? Bool { return b ? "true" : "false" }
        if let s = value as? String {
            return yamlQuotedString(s)
        }
        if let arr = value as? [Any] {
            if arr.isEmpty { return "[]" }
            return arr.map { item -> String in
                if item is [String: Any] || item is [Any] {
                    let nested = serializeYAML(item, indent: indent + 1)
                    let trimmed = nested.trimmingCharacters(in: .whitespaces)
                    return "\(pad)- \(trimmed)"
                } else {
                    return "\(pad)- \(serializeYAML(item, indent: 0))"
                }
            }.joined(separator: "\n")
        }
        if let dict = value as? [String: Any] {
            if dict.isEmpty { return "{}" }
            return dict.keys.sorted().map { k -> String in
                let key = yamlQuotedString(k)
                let v = dict[k]!
                if let subDict = v as? [String: Any], !subDict.isEmpty {
                    return "\(pad)\(key):\n\(serializeYAML(subDict, indent: indent + 1))"
                } else if let subArr = v as? [Any], !subArr.isEmpty {
                    return "\(pad)\(key):\n\(serializeYAML(subArr, indent: indent + 1))"
                } else {
                    return "\(pad)\(key): \(serializeYAML(v, indent: 0))"
                }
            }.joined(separator: "\n")
        }
        return "\(value)"
    }

    private static func yamlQuotedString(_ value: String) -> String {
        var quoted = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: quoted += "\\\""
            case 0x5C: quoted += "\\\\"
            case 0x08: quoted += "\\b"
            case 0x09: quoted += "\\t"
            case 0x0A: quoted += "\\n"
            case 0x0C: quoted += "\\f"
            case 0x0D: quoted += "\\r"
            case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029:
                quoted += String(format: "\\u%04X", scalar.value)
            default: quoted += String(scalar)
            }
        }
        return quoted + "\""
    }
}
