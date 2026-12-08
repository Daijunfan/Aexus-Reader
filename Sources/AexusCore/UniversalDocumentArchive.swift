import Foundation
import zlib

/// On-demand ZIP/package reader. Only requested XML/image members are inflated;
/// opening a workbook never expands every embedded media object into memory.
struct UniversalDocumentArchive {
    private struct Entry {
        let method: Int
        let size: Int
        let compressedSize: Int
        let offset: Int
    }
    private let data: Data?
    private let directory: URL?
    private let entries: [String: Entry]
    let paths: [String]

    init(url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if isDirectory.boolValue {
            directory = url
            data = nil
            entries = [:]
            let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])
            var members: [String] = []
            while let child = enumerator?.nextObject() as? URL {
                if (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    members.append(String(child.path.dropFirst(url.path.count + 1)))
                }
            }
            paths = members.sorted()
            return
        }
        directory = nil
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        data = bytes
        func u16(_ offset: Int) -> Int {
            guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }
        func u32(_ offset: Int) -> Int {
            u16(offset) | u16(offset + 2) << 16
        }
        guard bytes.count >= 22 else { throw UniversalDocumentConversionError.invalidArchive }
        var end: Int?
        for index in stride(from: bytes.count - 22, through: max(0, bytes.count - 65557), by: -1) {
            if u32(index) == 0x06054b50 { end = index; break }
        }
        guard let end else { throw UniversalDocumentConversionError.invalidArchive }
        let count = u16(end + 10)
        var offset = u32(end + 16)
        var found: [String: Entry] = [:]
        for _ in 0..<count {
            guard offset + 46 <= bytes.count, u32(offset) == 0x02014b50 else {
                throw UniversalDocumentConversionError.invalidArchive
            }
            let nameLength = u16(offset + 28)
            let extraLength = u16(offset + 30)
            let commentLength = u16(offset + 32)
            guard offset + 46 + nameLength + extraLength + commentLength <= bytes.count else {
                throw UniversalDocumentConversionError.invalidArchive
            }
            let nameData = bytes.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            if !name.isEmpty && !name.hasSuffix("/") {
                found[name] = Entry(method: u16(offset + 10), size: u32(offset + 24),
                                    compressedSize: u32(offset + 20), offset: u32(offset + 42))
            }
            offset += 46 + nameLength + extraLength + commentLength
        }
        entries = found
        paths = found.keys.sorted()
    }

    func contents(_ path: String) throws -> Data {
        if let directory {
            return try Data(contentsOf: directory.appendingPathComponent(path), options: .mappedIfSafe)
        }
        guard let bytes = data, let entry = entries[path],
              entry.offset >= 0, entry.offset + 30 <= bytes.count,
              entry.size <= 128 * 1024 * 1024 else {
            throw UniversalDocumentConversionError.missingContent(path)
        }
        func u16(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
        let start = entry.offset + 30 + u16(entry.offset + 26) + u16(entry.offset + 28)
        let end = start + entry.compressedSize
        guard start >= 0, end <= bytes.count else { throw UniversalDocumentConversionError.invalidArchive }
        let payload = bytes.subdata(in: start..<end)
        if entry.method == 0 { return payload }
        guard entry.method == 8 else { throw UniversalDocumentConversionError.invalidArchive }
        if entry.size == 0 { return Data() }
        var stream = z_stream()
        let status = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw UniversalDocumentConversionError.invalidArchive }
        defer { inflateEnd(&stream) }
        var result = Data(count: entry.size)
        let outcome: Int32 = result.withUnsafeMutableBytes { output in
            payload.withUnsafeBytes { input in
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = output.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(output.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard outcome == Z_STREAM_END, Int(stream.total_out) == entry.size else {
            throw UniversalDocumentConversionError.invalidArchive
        }
        return result
    }
}
