import Foundation
import zlib

// MARK: - Pure Native Swift + zlib Standard ZIP Reader & Writer (`MarginZipArchive`)
// Zero external binary dependencies; generates 100% spec-compliant PKZIP 2.0 archives
// for Anki `.apkg` packages and single-file `.marginpkg` bundles.

public struct MarginZipEntry: Sendable, Equatable {
    public let path: String
    public let data: Data
    public let modifiedAt: Date

    public init(path: String, data: Data, modifiedAt: Date = Date()) {
        self.path = path
        self.data = data
        self.modifiedAt = modifiedAt
    }
}

public enum MarginZipError: LocalizedError, Sendable {
    case invalidArchive(String)
    case compressionFailed(Int32)
    case decompressionFailed(Int32)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let msg): return "Invalid ZIP archive: \(msg)"
        case .compressionFailed(let code): return "zlib deflate failed with code \(code)"
        case .decompressionFailed(let code): return "zlib inflate failed with code \(code)"
        case .ioFailed(let msg): return "ZIP I/O error: \(msg)"
        }
    }
}

public enum MarginZipArchive {
    /// Builds an in-memory PKZIP archive from the provided entries.
    public static func archive(entries: [MarginZipEntry], compress: Bool = true) throws -> Data {
        var output = Data()
        var centralDirectory = Data()
        let entryCount = UInt16(clamping: entries.count)

        for entry in entries {
            let cleanPath = entry.path
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let nameData = cleanPath.data(using: .utf8), !nameData.isEmpty else { continue }

            let rawData = entry.data
            let crc = computeCRC32(rawData)
            let uncompressedSize = UInt32(clamping: rawData.count)

            let payload: Data
            let method: UInt16
            if compress && rawData.count >= 64 {
                let compressed = try rawDeflate(rawData)
                if compressed.count < rawData.count {
                    payload = compressed
                    method = 8 // Deflate
                } else {
                    payload = rawData
                    method = 0 // Store
                }
            } else {
                payload = rawData
                method = 0 // Store
            }

            let compressedSize = UInt32(clamping: payload.count)
            let localHeaderOffset = UInt32(clamping: output.count)
            let (dosTime, dosDate) = msDosDateTime(from: entry.modifiedAt)
            let utf8Flag: UInt16 = 0x0800

            // Local File Header (0x04034b50)
            output.appendMarginUInt32LE(0x04034b50)
            output.appendMarginUInt16LE(20)
            output.appendMarginUInt16LE(utf8Flag)
            output.appendMarginUInt16LE(method)
            output.appendMarginUInt16LE(dosTime)
            output.appendMarginUInt16LE(dosDate)
            output.appendMarginUInt32LE(crc)
            output.appendMarginUInt32LE(compressedSize)
            output.appendMarginUInt32LE(uncompressedSize)
            output.appendMarginUInt16LE(UInt16(clamping: nameData.count))
            output.appendMarginUInt16LE(0)
            output.append(nameData)
            output.append(payload)

            // Central Directory File Header (0x02014b50)
            centralDirectory.appendMarginUInt32LE(0x02014b50)
            centralDirectory.appendMarginUInt16LE(0x0314)
            centralDirectory.appendMarginUInt16LE(20)
            centralDirectory.appendMarginUInt16LE(utf8Flag)
            centralDirectory.appendMarginUInt16LE(method)
            centralDirectory.appendMarginUInt16LE(dosTime)
            centralDirectory.appendMarginUInt16LE(dosDate)
            centralDirectory.appendMarginUInt32LE(crc)
            centralDirectory.appendMarginUInt32LE(compressedSize)
            centralDirectory.appendMarginUInt32LE(uncompressedSize)
            centralDirectory.appendMarginUInt16LE(UInt16(clamping: nameData.count))
            centralDirectory.appendMarginUInt16LE(0)
            centralDirectory.appendMarginUInt16LE(0)
            centralDirectory.appendMarginUInt16LE(0)
            centralDirectory.appendMarginUInt16LE(0)
            centralDirectory.appendMarginUInt32LE(0x81A40000)
            centralDirectory.appendMarginUInt32LE(localHeaderOffset)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(clamping: output.count)
        let cdSize = UInt32(clamping: centralDirectory.count)
        output.append(centralDirectory)

        // End of Central Directory Record (0x06054b50)
        output.appendMarginUInt32LE(0x06054b50)
        output.appendMarginUInt16LE(0)
        output.appendMarginUInt16LE(0)
        output.appendMarginUInt16LE(entryCount)
        output.appendMarginUInt16LE(entryCount)
        output.appendMarginUInt32LE(cdSize)
        output.appendMarginUInt32LE(cdOffset)
        output.appendMarginUInt16LE(0)

        return output
    }

    public static func writeArchive(entries: [MarginZipEntry], to url: URL, compress: Bool = true) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try archive(entries: entries, compress: compress)
        try data.write(to: url, options: .atomic)
    }

    /// Reads all files from a standard PKZIP archive.
    public static func unarchive(data: Data, selecting names: Set<String>? = nil) throws -> [String: Data] {
        guard data.count >= 22 else {
            throw MarginZipError.invalidArchive("File smaller than minimum EOCD size")
        }
        let minOffset = max(0, data.count - 65557)
        var eocdOffset: Int? = nil
        var cursor = data.count - 22
        while cursor >= minOffset {
            if data.readMarginUInt32LE(at: cursor) == 0x06054b50 {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocd = eocdOffset else {
            throw MarginZipError.invalidArchive("Missing End of Central Directory signature")
        }

        let totalEntries = Int(data.readMarginUInt16LE(at: eocd + 10))
        let cdOffset = Int(data.readMarginUInt32LE(at: eocd + 16))
        var result: [String: Data] = [:]
        var pos = cdOffset

        for _ in 0..<totalEntries {
            guard pos + 46 <= data.count, data.readMarginUInt32LE(at: pos) == 0x02014b50 else {
                throw MarginZipError.invalidArchive("Corrupt Central Directory entry at \(pos)")
            }
            let method = data.readMarginUInt16LE(at: pos + 10)
            let expectedCRC = data.readMarginUInt32LE(at: pos + 16)
            let compSize = Int(data.readMarginUInt32LE(at: pos + 20))
            let expectedUncompSize = Int(data.readMarginUInt32LE(at: pos + 24))
            let nameLen = Int(data.readMarginUInt16LE(at: pos + 28))
            let extraLen = Int(data.readMarginUInt16LE(at: pos + 30))
            let commentLen = Int(data.readMarginUInt16LE(at: pos + 32))
            let localOffset = Int(data.readMarginUInt32LE(at: pos + 42))

            guard pos + 46 + nameLen <= data.count else {
                throw MarginZipError.invalidArchive("Truncated entry filename")
            }
            let nameData = data.subdata(in: (pos + 46)..<(pos + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            pos += 46 + nameLen + extraLen + commentLen

            if name.hasSuffix("/") || names?.contains(name) == false { continue }

            guard localOffset + 30 <= data.count, data.readMarginUInt32LE(at: localOffset) == 0x04034b50 else {
                throw MarginZipError.invalidArchive("Invalid Local File Header for \(name)")
            }
            let localFlags = data.readMarginUInt16LE(at: localOffset + 6)
            if (localFlags & 0x0008) == 0 {
                let localCRC = data.readMarginUInt32LE(at: localOffset + 14)
                let localCompSize = Int(data.readMarginUInt32LE(at: localOffset + 18))
                let localUncompSize = Int(data.readMarginUInt32LE(at: localOffset + 22))
                guard localCRC == expectedCRC,
                      localCompSize == compSize,
                      localUncompSize == expectedUncompSize else {
                    throw MarginZipError.invalidArchive("Local/Central header metadata mismatch for \(name)")
                }
            }
            let localNameLen = Int(data.readMarginUInt16LE(at: localOffset + 26))
            let localExtraLen = Int(data.readMarginUInt16LE(at: localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= data.count else {
                throw MarginZipError.invalidArchive("Truncated payload for \(name)")
            }

            let slice = data.subdata(in: dataStart..<(dataStart + compSize))
            let unpacked: Data
            switch method {
            case 0:
                unpacked = slice
            case 8:
                unpacked = try rawInflate(slice, expectedSize: expectedUncompSize)
            default:
                throw MarginZipError.invalidArchive("Unsupported ZIP compression method \(method)")
            }
            guard unpacked.count == expectedUncompSize else {
                throw MarginZipError.invalidArchive(
                    "Uncompressed size mismatch for \(name) (expected \(expectedUncompSize), got \(unpacked.count))"
                )
            }
            let actualCRC = computeCRC32(unpacked)
            guard actualCRC == expectedCRC else {
                throw MarginZipError.invalidArchive(
                    "CRC-32 integrity check failed for \(name) (expected \(String(format: "%08x", expectedCRC)), got \(String(format: "%08x", actualCRC)))"
                )
            }
            result[name] = unpacked
        }
        return result
    }

    public static func computeCRC32(_ data: Data) -> UInt32 {
        let initial = crc32(0, nil, 0)
        return data.withUnsafeBytes { rawBuf -> UInt32 in
            guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else {
                return UInt32(initial)
            }
            var running = initial
            var remaining = rawBuf.count
            var ptr = base
            while remaining > 0 {
                let chunk = min(remaining, Int(UInt32.max))
                running = crc32(running, ptr, uInt(chunk))
                ptr = ptr.advanced(by: chunk)
                remaining -= chunk
            }
            return UInt32(running & 0xFFFF_FFFF)
        }
    }

    private static func rawDeflate(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw MarginZipError.compressionFailed(initStatus)
        }
        defer { deflateEnd(&stream) }

        let chunkSize = max(16384, data.count / 2 + 128)
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        try data.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase)
            stream.avail_in = uInt(srcRaw.count)

            var status: Int32 = Z_OK
            repeat {
                let produced: Int = try buffer.withUnsafeMutableBufferPointer { dstBuf in
                    stream.next_out = dstBuf.baseAddress
                    stream.avail_out = uInt(dstBuf.count)
                    status = deflate(&stream, Z_FINISH)
                    if status == Z_STREAM_ERROR {
                        throw MarginZipError.compressionFailed(status)
                    }
                    return dstBuf.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    out.append(buffer, count: produced)
                }
            } while status == Z_OK
            if status != Z_STREAM_END {
                throw MarginZipError.compressionFailed(status)
            }
        }
        return out
    }

    private static func rawInflate(_ data: Data, expectedSize: Int) throws -> Data {
        if data.isEmpty { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw MarginZipError.decompressionFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        var out = Data()
        out.reserveCapacity(max(expectedSize, data.count * 2))
        let chunkSize = max(16384, min(expectedSize + 64, 262_144))
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        try data.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase)
            stream.avail_in = uInt(srcRaw.count)

            var status: Int32 = Z_OK
            var lastProduced: Int = 0
            repeat {
                let produced: Int = try buffer.withUnsafeMutableBufferPointer { dstBuf in
                    stream.next_out = dstBuf.baseAddress
                    stream.avail_out = uInt(dstBuf.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    if status != Z_OK && status != Z_STREAM_END {
                        throw MarginZipError.decompressionFailed(status)
                    }
                    return dstBuf.count - Int(stream.avail_out)
                }
                lastProduced = produced
                if produced > 0 {
                    out.append(buffer, count: produced)
                }
            } while status != Z_STREAM_END && (stream.avail_in > 0 || lastProduced > 0)
        }
        return out
    }

    private static func msDosDateTime(from date: Date) -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, comps.year ?? 2026)) - 1980
        let month = max(1, min(12, comps.month ?? 1))
        let day = max(1, min(31, comps.day ?? 1))
        let hour = max(0, min(23, comps.hour ?? 0))
        let minute = max(0, min(59, comps.minute ?? 0))
        let second = max(0, min(59, comps.second ?? 0)) / 2

        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendMarginUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendMarginUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readMarginUInt16LE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    func readMarginUInt32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1])
        let b2 = UInt32(self[startIndex + offset + 2])
        let b3 = UInt32(self[startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }
}
