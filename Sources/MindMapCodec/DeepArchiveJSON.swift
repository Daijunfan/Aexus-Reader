import Foundation
import MindMapCore

/// Foundation's JSON decoder limits container nesting. A .xmind topic uses
/// three containers per level (topic / children / attached), so real maps
/// can hit that limit even at fewer than 200 topic levels.
enum DeepArchiveJSON {
    static func read(_ data: Data) throws -> JSONValue {
        var parser = Parser(bytes: Array(data))
        if parser.bytes.starts(with: [0xef, 0xbb, 0xbf]) { parser.offset = 3 }
        let result = try parser.readValue(depth: 0)
        parser.whitespace()
        guard parser.offset == parser.bytes.count else { throw parser.error("Trailing JSON data") }
        return result
    }

    static func write(_ value: JSONValue) throws -> Data {
        var writer = Writer()
        try writer.write(value, depth: 0)
        return Data(writer.bytes)
    }

    private struct Parser {
        let bytes: [UInt8]
        var offset = 0
        func error(_ text: String) -> MindMapArchiveError {
            .invalidContent("\(text) at JSON byte \(offset)")
        }
        mutating func whitespace() {
            while offset < bytes.count && [0x20, 0x09, 0x0a, 0x0d].contains(bytes[offset]) { offset += 1 }
        }
        mutating func take(_ byte: UInt8) -> Bool {
            guard offset < bytes.count, bytes[offset] == byte else { return false }
            offset += 1; return true
        }
        mutating func literal(_ word: String) throws {
            for byte in word.utf8 {
                guard take(byte) else { throw error("Invalid JSON literal") }
            }
        }
        mutating func readString() throws -> String {
            guard take(0x22) else { throw error("Expected JSON string") }
            let start = offset - 1
            var escaped = false
            while offset < bytes.count {
                let b = bytes[offset]
                offset += 1
                if b == 0x22 {
                    if !escaped {
                        guard let result = String(bytes: bytes[(start + 1)..<(offset - 1)], encoding: .utf8) else {
                            throw error("Invalid UTF-8 string")
                        }
                        return result
                    }
                    // Delegate just the isolated scalar to Foundation, including
                    // escaped UTF-16 surrogate pairs and control-character validation.
                    return try JSONDecoder().decode(String.self, from: Data(bytes[start..<offset]))
                }
                if b < 0x20 { throw error("Unescaped control character") }
                if b == 0x5c {
                    escaped = true
                    guard offset < bytes.count else { throw error("Incomplete JSON escape") }
                    offset += 1
                }
            }
            throw error("Unterminated JSON string")
        }
        var isDigit: Bool { offset < bytes.count && bytes[offset] >= 0x30 && bytes[offset] <= 0x39 }
        mutating func readNumber() throws -> JSONValue {
            let start = offset
            _ = take(0x2d)
            guard isDigit else { throw error("Expected JSON number") }
            if !take(0x30) { while isDigit { offset += 1 } }
            if take(0x2e) {
                guard isDigit else { throw error("Expected fraction digits") }
                while isDigit { offset += 1 }
            }
            if take(0x65) || take(0x45) {
                if !take(0x2b) { _ = take(0x2d) }
                guard isDigit else { throw error("Expected exponent digits") }
                while isDigit { offset += 1 }
            }
            guard let number = Double(String(decoding: bytes[start..<offset], as: UTF8.self)), number.isFinite else {
                throw error("Unsupported JSON number")
            }
            return .number(number)
        }
        mutating func readValue(depth: Int) throws -> JSONValue {
            guard depth <= 4096 else { throw error("JSON nesting exceeds 4096 containers") }
            whitespace()
            guard offset < bytes.count else { throw error("Unexpected end of JSON") }
            switch bytes[offset] {
            case 0x22: return .string(try readString())
            case 0x74: try literal("true"); return .bool(true)
            case 0x66: try literal("false"); return .bool(false)
            case 0x6e: try literal("null"); return .null
            case 0x5b:
                offset += 1; whitespace()
                var array: [JSONValue] = []
                if take(0x5d) { return .array(array) }
                while true {
                    array.append(try readValue(depth: depth + 1))
                    whitespace()
                    if take(0x5d) { return .array(array) }
                    guard take(0x2c) else { throw error("Expected comma or closing array") }
                }
            case 0x7b:
                offset += 1; whitespace()
                var object: JSONObject = [:]
                if take(0x7d) { return .object(object) }
                while true {
                    whitespace()
                    let key = try readString()
                    whitespace()
                    guard take(0x3a) else { throw error("Expected colon") }
                    object[key] = try readValue(depth: depth + 1)
                    whitespace()
                    if take(0x7d) { return .object(object) }
                    guard take(0x2c) else { throw error("Expected comma or closing object") }
                }
            default: return try readNumber()
            }
        }
    }

    private struct Writer {
        var bytes: [UInt8] = []
        mutating func append(_ string: String) { bytes.append(contentsOf: string.utf8) }
        mutating func string(_ string: String) {
            bytes.append(0x22)
            let hex = Array("0123456789abcdef".utf8)
            for byte in string.utf8 {
                switch byte {
                case 0x22: bytes.append(contentsOf: [0x5c, 0x22])
                case 0x5c: bytes.append(contentsOf: [0x5c, 0x5c])
                case 0...31: bytes.append(contentsOf: [0x5c, 0x75, 0x30, 0x30, hex[Int(byte >> 4)], hex[Int(byte & 15)]])
                default: bytes.append(byte)
                }
            }
            bytes.append(0x22)
        }
        mutating func write(_ value: JSONValue, depth: Int) throws {
            guard depth <= 4096 else { throw MindMapArchiveError.invalidContent("JSON nesting exceeds 4096 containers") }
            switch value {
            case .null: append("null")
            case .bool(let v): append(v ? "true" : "false")
            case .number(let v):
                guard v.isFinite else { throw MindMapArchiveError.invalidContent("Non-finite JSON number") }
                append(String(v))
            case .string(let v): string(v)
            case .array(let values):
                bytes.append(0x5b)
                for (index, item) in values.enumerated() {
                    if index != 0 { bytes.append(0x2c) }
                    try write(item, depth: depth + 1)
                }
                bytes.append(0x5d)
            case .object(let values):
                bytes.append(0x7b)
                for (index, key) in values.keys.sorted().enumerated() {
                    if index != 0 { bytes.append(0x2c) }
                    string(key); bytes.append(0x3a)
                    if let item = values[key] { try write(item, depth: depth + 1) }
                }
                bytes.append(0x7d)
            }
        }
    }
}
