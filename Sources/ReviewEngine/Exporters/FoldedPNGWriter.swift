import CoreGraphics
import Foundation
import zlib

/// Writes top-down RGBA strips into one PNG. Working memory depends on strip
/// size, so a long document does not require a document-sized bitmap.
enum FoldedPNGWriter {
    static func write(to url: URL, width: Int, height: Int,
                      render: (_ append: (CGContext) throws -> Void) throws -> Void) throws {
        guard width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max),
              FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw AnnotatedPDFExportError.writeFailed(url.path)
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }

        func bigEndian(_ number: UInt32) -> Data {
            withUnsafeBytes(of: number.bigEndian) { Data($0) }
        }
        func chunk(_ name: String, _ payload: Data = Data()) throws {
            var data = Data(name.utf8)
            data.append(payload)
            let crc = data.withUnsafeBytes { raw in
                crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, uInt(raw.count))
            }
            try file.write(contentsOf: bigEndian(UInt32(payload.count)))
            try file.write(contentsOf: data)
            try file.write(contentsOf: bigEndian(UInt32(truncatingIfNeeded: crc)))
        }

        try file.write(contentsOf: Data([137, 80, 78, 71, 13, 10, 26, 10]))
        try chunk("IHDR", bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + Data([8, 6, 0, 0, 0]))
        try chunk("sRGB", Data([0]))

        var storage = z_stream()
        try withUnsafeMutablePointer(to: &storage) { stream in
            guard deflateInit_(stream, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw AnnotatedPDFExportError.writeFailed(url.path)
            }
            defer { deflateEnd(stream) }
            var output = Data(count: 65_536)
            func compress(_ input: Data, finish: Bool = false) throws {
                try input.withUnsafeBytes { raw in
                    stream.pointee.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                    stream.pointee.avail_in = uInt(raw.count)
                    defer { stream.pointee.next_in = nil }
                    repeat {
                        let (status, count) = output.withUnsafeMutableBytes { buffer -> (Int32, Int) in
                            stream.pointee.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                            stream.pointee.avail_out = uInt(buffer.count)
                            let result = deflate(stream, finish ? Z_FINISH : Z_NO_FLUSH)
                            stream.pointee.next_out = nil
                            return (result, buffer.count - Int(stream.pointee.avail_out))
                        }
                        guard status == Z_OK || status == Z_STREAM_END else {
                            throw AnnotatedPDFExportError.writeFailed(url.path)
                        }
                        if count > 0 { try chunk("IDAT", output.prefix(count)) }
                        if status == Z_STREAM_END { return }
                    } while finish || stream.pointee.avail_in > 0
                }
            }

            let stride = width * 4
            var rowsWritten = 0
            try render { strip in
                try Task.checkCancellation()
                guard strip.width == width, strip.bitsPerPixel == 32, strip.bytesPerRow >= stride,
                      strip.height <= height - rowsWritten, let pixels = strip.data else {
                    throw AnnotatedPDFExportError.writeFailed(url.path)
                }
                // PNG filter byte 0 precedes each scanline. CGContext's first
                // memory row is the top row of the rendered tile.
                var scanlines = Data(count: strip.height * (stride + 1))
                scanlines.withUnsafeMutableBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    for row in 0..<strip.height {
                        base.advanced(by: row * (stride + 1) + 1)
                            .copyMemory(from: pixels.advanced(by: row * strip.bytesPerRow), byteCount: stride)
                    }
                }
                try compress(scanlines)
                rowsWritten += strip.height
            }
            guard rowsWritten == height else { throw AnnotatedPDFExportError.writeFailed(url.path) }
            try compress(Data(), finish: true)
        }
        try chunk("IEND")
        try file.close()
    }
}
