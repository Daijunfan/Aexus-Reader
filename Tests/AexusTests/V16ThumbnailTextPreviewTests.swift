import Foundation
import XCTest
@testable import ReaderEngine

/// Pure byte-decoding checks plus one scoped temporary-file fixture.
/// These tests do not create a cache, renderer, application, or window.
final class V16ThumbnailTextPreviewTests: XCTestCase {
    private typealias Cache = ReaderPageThumbnailCache

    func testUTF8PrefixKeepsCompleteTextWhenChineseOrEmojiIsCutMidScalar() {
        let beforeChinese = "Heading: "
        let beforeEmoji = beforeChinese + "中文"
        let source = Data((beforeEmoji + "🙂tail").utf8)

        for partialBytes in 1..<3 {
            let prefix = Data(source.prefix(beforeChinese.utf8.count + partialBytes))
            XCTAssertEqual(
                Cache.decodeTextPreviewPrefix(prefix, mayBeTruncated: true),
                beforeChinese,
                "A \(partialBytes)-byte Chinese prefix must not corrupt preceding text."
            )
        }

        for partialBytes in 1..<4 {
            let prefix = Data(source.prefix(beforeEmoji.utf8.count + partialBytes))
            XCTAssertEqual(
                Cache.decodeTextPreviewPrefix(prefix, mayBeTruncated: true),
                beforeEmoji,
                "A \(partialBytes)-byte emoji prefix must retain the preceding Chinese text."
            )
        }

        let completeEmoji = Data(source.prefix(beforeEmoji.utf8.count + 4))
        XCTAssertEqual(
            Cache.decodeTextPreviewPrefix(completeEmoji, mayBeTruncated: true),
            beforeEmoji + "🙂",
            "A complete scalar at the byte limit must not be removed."
        )
    }

    func testUTF16BOMPrefixesPreserveTextBeforeAnIncompleteSurrogatePair() {
        // Each fixture encodes A, 中, then U+1F642 (D83D DE42).
        let fixtures: [(name: String, bom: [UInt8], text: [UInt8], emoji: [UInt8])] = [
            ("LE", [0xff, 0xfe], [0x41, 0x00, 0x2d, 0x4e], [0x3d, 0xd8, 0x42, 0xde]),
            ("BE", [0xfe, 0xff], [0x00, 0x41, 0x4e, 0x2d], [0xd8, 0x3d, 0xde, 0x42])
        ]

        for fixture in fixtures {
            for partialBytes in 1..<4 {
                var prefix = Data(fixture.bom + fixture.text)
                prefix.append(contentsOf: fixture.emoji.prefix(partialBytes))
                XCTAssertEqual(
                    Cache.decodeTextPreviewPrefix(prefix, mayBeTruncated: true),
                    "A中",
                    "UTF-16\(fixture.name) must discard only the incomplete \(partialBytes)-byte surrogate suffix."
                )
            }

            let complete = Data(fixture.bom + fixture.text + fixture.emoji)
            XCTAssertEqual(
                Cache.decodeTextPreviewPrefix(complete, mayBeTruncated: false),
                "A中🙂",
                "UTF-16\(fixture.name) must preserve a complete pair and omit the BOM."
            )
        }
    }

    func testUTF32BOMPrefixesDiscardIncompleteUnitsWithoutChangingByteOrder() {
        // Explicit byte fixtures also distinguish the UTF-32LE BOM from UTF-16LE.
        let fixtures: [(name: String, bom: [UInt8], text: [UInt8], emoji: [UInt8])] = [
            (
                "LE", [0xff, 0xfe, 0x00, 0x00],
                [0x41, 0x00, 0x00, 0x00, 0x2d, 0x4e, 0x00, 0x00],
                [0x42, 0xf6, 0x01, 0x00]
            ),
            (
                "BE", [0x00, 0x00, 0xfe, 0xff],
                [0x00, 0x00, 0x00, 0x41, 0x00, 0x00, 0x4e, 0x2d],
                [0x00, 0x01, 0xf6, 0x42]
            )
        ]

        for fixture in fixtures {
            for partialBytes in 1..<4 {
                var prefix = Data(fixture.bom + fixture.text)
                prefix.append(contentsOf: fixture.emoji.prefix(partialBytes))
                XCTAssertEqual(
                    Cache.decodeTextPreviewPrefix(prefix, mayBeTruncated: true),
                    "A中",
                    "UTF-32\(fixture.name) must keep complete units before a \(partialBytes)-byte suffix."
                )
            }

            let complete = Data(fixture.bom + fixture.text + fixture.emoji)
            XCTAssertEqual(
                Cache.decodeTextPreviewPrefix(complete, mayBeTruncated: false),
                "A中🙂",
                "UTF-32\(fixture.name) must preserve the supplementary scalar and omit the BOM."
            )
        }
    }

    func testBoundedFilePreviewReturnsOnlyTheRequestedCompletePrefix() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "aexus-v16-thumbnail-text-\(UUID().uuidString)", isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("large.md")
        let expected = "# Heading\n中文🙂\n"
        var contents = Data((expected + "🚀UNREAD_TAIL\n").utf8)
        contents.append(Data(repeating: 0x78, count: 128 * 1024))
        XCTAssertGreaterThan(contents.count, 65_536)
        try contents.write(to: url)

        let boundary = expected.utf8.count
        XCTAssertEqual(Cache.readBoundedTextPreview(at: url, maximumBytes: boundary), expected)

        // A byte limit may split a scalar. No bytes beyond the requested prefix
        // may be decoded to complete it or to append any of the unread tail.
        for partialBytes in 1..<4 {
            XCTAssertEqual(
                Cache.readBoundedTextPreview(at: url, maximumBytes: boundary + partialBytes),
                expected,
                "The file preview must stop inside the rocket's \(partialBytes)-byte prefix."
            )
        }

        XCTAssertEqual(
            Cache.readBoundedTextPreview(at: url, maximumBytes: boundary + 4),
            expected + "🚀",
            "The first scalar beyond the earlier limit appears only when fully included."
        )
    }
}
