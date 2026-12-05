import Foundation
import MarginCore

/// A source coordinate for a native EPUB selection. Keeping the selected range avoids
/// repainting every repeated sentence in a chapter or jumping to its first occurrence.
struct EPUBExcerptTextAnchor: Codable, Equatable, Sendable {
    let sourceByteCount: Int
    let sourceModifiedAt: Date?
    var sourceInode: UInt64? = nil
    var sourceDevice: UInt64? = nil
    let sectionIndex: Int
    let location: Int
    let length: Int

    var range: NSRange { NSRange(location: max(0, location), length: max(0, length)) }
    static func storageKey(excerptID: String) -> String { "reader.epub.excerpt-anchor.\(excerptID)" }

    static func capture(selection: NSRange, selectedText: String, sectionIndex: Int, version: NativeReaderSourceVersion) -> Self? {
        guard selection.location != NSNotFound, selection.location >= 0, selection.length > 0 else { return nil }
        let clean = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let source = selectedText as NSString
        let trimmed = source.range(of: clean)
        guard trimmed.location != NSNotFound, NSMaxRange(trimmed) <= selection.length else { return nil }
        return Self(sourceByteCount: version.byteCount, sourceModifiedAt: version.modifiedAt,
                    sourceInode: version.inode, sourceDevice: version.device,
                    sectionIndex: sectionIndex, location: selection.location + trimmed.location, length: trimmed.length)
    }

    func verifiedRange(in text: NSString, excerptText: String, sectionIndex: Int, version: NativeReaderSourceVersion?) -> NSRange? {
        guard let version, self.sectionIndex == sectionIndex,
              sourceByteCount == version.byteCount, sourceModifiedAt == version.modifiedAt,
              sourceInode == version.inode, sourceDevice == version.device,
              location >= 0, length > 0, location <= text.length, length <= text.length - location,
              text.substring(with: range) == excerptText else { return nil }
        return range
    }

    func matches(sectionIndex: Int, version: NativeReaderSourceVersion?) -> Bool {
        guard let version else { return false }
        return self.sectionIndex == sectionIndex && sourceByteCount == version.byteCount && sourceModifiedAt == version.modifiedAt
            && sourceInode == version.inode && sourceDevice == version.device
    }

    static func load(excerptID: String, database: MarginDatabase) -> Self? {
        database.getSetting(forKey: storageKey(excerptID: excerptID)).flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save(excerptID: String, database: MarginDatabase) {
        guard let data = try? JSONEncoder().encode(self), let json = String(data: data, encoding: .utf8) else { return }
        database.setSetting(json, forKey: Self.storageKey(excerptID: excerptID))
    }
}
