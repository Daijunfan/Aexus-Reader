import Foundation
import AppKit
import zlib
import ImageIO
import MarginCore

// MARK: - Pure Swift Zero-WebView Offline EPUB 2/3 Archive, OPF, TOC & XHTML Parser

public enum EPUBBlockKind: Sendable, Equatable {
    case heading(level: Int)
    case paragraph
    case blockquote
    case codeBlock
    case listItem(ordered: Bool, index: Int, depth: Int)
    case image(archivePath: String, alt: String)
    case table(rows: [[String]], headerRowCount: Int)
    case horizontalRule
}

public struct EPUBInlineRun: Sendable, Equatable {
    public var text: String
    public var isBold: Bool
    public var isItalic: Bool
    public var isCode: Bool
    public var isUnderline: Bool
    public var linkHref: String?
    public var isStrikethrough: Bool
    public var fontScale: Double
    public var baselineShift: Double

    public init(
        text: String,
        isBold: Bool = false,
        isItalic: Bool = false,
        isCode: Bool = false,
        isUnderline: Bool = false,
        linkHref: String? = nil,
        isStrikethrough: Bool = false,
        fontScale: Double = 1,
        baselineShift: Double = 0
    ) {
        self.text = text
        self.isBold = isBold
        self.isItalic = isItalic
        self.isCode = isCode
        self.isUnderline = isUnderline
        self.linkHref = linkHref
        self.isStrikethrough = isStrikethrough
        self.fontScale = fontScale
        self.baselineShift = baselineShift
    }
}

public struct EPUBContentBlock: Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: EPUBBlockKind
    public let runs: [EPUBInlineRun]
    public let isListContinuation: Bool

    public init(id: String = UUID().uuidString, kind: EPUBBlockKind, runs: [EPUBInlineRun] = [], isListContinuation: Bool = false) {
        self.id = id
        self.kind = kind
        self.runs = runs
        self.isListContinuation = isListContinuation
    }

    public var plainText: String {
        if case .table(let rows, _) = kind {
            return rows.map { $0.joined(separator: "   ") }.joined(separator: "\n")
        }
        return runs.map(\.text).joined()
    }
}

public struct EPUBSection: Identifiable, Sendable {
    public let id: String
    public let index: Int
    public let title: String
    public let archivePath: String
    public let blocks: [EPUBContentBlock]
    public let plainText: String
    public let anchorTextByID: [String: String]

    public init(
        id: String,
        index: Int,
        title: String,
        archivePath: String,
        blocks: [EPUBContentBlock],
        plainText: String,
        anchorTextByID: [String: String] = [:]
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.archivePath = archivePath
        self.blocks = blocks
        self.plainText = plainText
        self.anchorTextByID = anchorTextByID
    }
}

public final class EPUBArchiveReader: @unchecked Sendable {
    public struct EntryMeta: Sendable {
        public let path: String
        public let compressionMethod: UInt16
        public let compressedSize: Int
        public let uncompressedSize: Int
        public let localHeaderOffset: Int
    }

    private let archiveData: Data
    private let entriesByNormalizedPath: [String: EntryMeta]
    public let allPaths: [String]

    public init?(url: URL) {
        guard !Task.isCancelled else { return nil }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= 22 else {
            return nil
        }
        self.archiveData = data

        // Locate End of Central Directory (0x06054b50) scanning backwards from EOF
        var eocdOffset = -1
        let minOffset = max(0, data.count - 65557)
        for i in stride(from: data.count - 22, through: minOffset, by: -1) {
            if data[i] == 0x50 && data[i + 1] == 0x4B && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
                eocdOffset = i
                break
            }
        }
        guard eocdOffset >= 0 else { return nil }

        func readU16(_ off: Int) -> UInt16 {
            guard off + 1 < data.count else { return 0 }
            return UInt16(data[off]) | (UInt16(data[off + 1]) << 8)
        }
        func readU32(_ off: Int) -> Int {
            guard off + 3 < data.count else { return 0 }
            return Int(data[off])
                | (Int(data[off + 1]) << 8)
                | (Int(data[off + 2]) << 16)
                | (Int(data[off + 3]) << 24)
        }

        let totalEntries = Int(readU16(eocdOffset + 10))
        let centralDirOffset = readU32(eocdOffset + 16)
        guard centralDirOffset >= 0 && centralDirOffset < data.count else { return nil }

        var map: [String: EntryMeta] = [:]
        var orderedPaths: [String] = []
        var pos = centralDirOffset

        for _ in 0..<totalEntries {
            guard !Task.isCancelled else { return nil }
            guard pos + 46 <= data.count else { break }
            // Verify Central Directory File Header signature 0x02014b50
            guard data[pos] == 0x50 && data[pos + 1] == 0x4B && data[pos + 2] == 0x01 && data[pos + 3] == 0x02 else {
                break
            }
            let method = readU16(pos + 10)
            let compSize = readU32(pos + 20)
            let uncompSize = readU32(pos + 24)
            let nameLen = Int(readU16(pos + 28))
            let extraLen = Int(readU16(pos + 30))
            let commentLen = Int(readU16(pos + 32))
            let localHeaderOff = readU32(pos + 42)

            let nameStart = pos + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= data.count else { break }
            let nameSlice = data.subdata(in: nameStart..<nameEnd)
            let rawName = String(data: nameSlice, encoding: .utf8)
                ?? String(data: nameSlice, encoding: .isoLatin1)
                ?? ""
            // ZIP entry names are literal; percent signs and # are valid filename characters.
            let norm = Self.canonicalArchivePath(rawName)
            if !norm.isEmpty && !norm.hasSuffix("/") {
                let meta = EntryMeta(
                    path: norm,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localHeaderOff
                )
                map[norm] = meta
                map[norm.lowercased()] = meta
                orderedPaths.append(norm)
            }
            pos = nameEnd + extraLen + commentLen
        }

        self.entriesByNormalizedPath = map
        self.allPaths = orderedPaths
    }

    public static func normalizeArchivePath(_ raw: String) -> String {
        // Split URI delimiters before decoding: %23 belongs to the filename, not a fragment.
        let path = raw.components(separatedBy: "#").first?.components(separatedBy: "?").first ?? raw
        return canonicalArchivePath(path.removingPercentEncoding ?? path)
    }

    private static func canonicalArchivePath(_ raw: String) -> String {
        let parts = raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
        var stack: [String] = []
        for part in parts {
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(String(part))
            }
        }
        return stack.joined(separator: "/")
    }

    public static func resolveRelativePath(_ href: String, relativeTo baseFilePath: String) -> String {
        let path = href.components(separatedBy: "#").first?.components(separatedBy: "?").first ?? href
        let cleanHref = path.removingPercentEncoding ?? path
        // An in-document #anchor references the base file itself, not its directory.
        if cleanHref.isEmpty { return canonicalArchivePath(baseFilePath) }
        if cleanHref.hasPrefix("/") {
            return canonicalArchivePath(cleanHref)
        }
        let baseDir = (baseFilePath as NSString).deletingLastPathComponent
        if baseDir.isEmpty {
            return canonicalArchivePath(cleanHref)
        }
        return canonicalArchivePath("\(baseDir)/\(cleanHref)")
    }

    public func extractData(at rawPath: String) -> Data? {
        guard !Task.isCancelled else { return nil }
        if rawPath.lowercased().hasPrefix("data:") {
            guard let commaIdx = rawPath.firstIndex(of: ",") else { return nil }
            let meta = rawPath[rawPath.startIndex..<commaIdx].lowercased()
            let payload = String(rawPath[rawPath.index(after: commaIdx)...])
            if meta.contains(";base64") {
                return Data(base64Encoded: payload, options: [.ignoreUnknownCharacters])
            }
            return (payload.removingPercentEncoding ?? payload).data(using: .utf8)
        }
        let literalPath = Self.canonicalArchivePath(rawPath)
        let norm = Self.normalizeArchivePath(rawPath)
        guard let meta = entriesByNormalizedPath[literalPath] ?? entriesByNormalizedPath[literalPath.lowercased()]
                ?? entriesByNormalizedPath[norm] ?? entriesByNormalizedPath[norm.lowercased()] else {
            return nil
        }
        let lh = meta.localHeaderOffset
        guard lh >= 0 && lh + 30 <= archiveData.count else { return nil }
        guard archiveData[lh] == 0x50 && archiveData[lh + 1] == 0x4B && archiveData[lh + 2] == 0x03 && archiveData[lh + 3] == 0x04 else {
            return nil
        }
        let localNameLen = Int(archiveData[lh + 26]) | (Int(archiveData[lh + 27]) << 8)
        let localExtraLen = Int(archiveData[lh + 28]) | (Int(archiveData[lh + 29]) << 8)
        let payloadStart = lh + 30 + localNameLen + localExtraLen
        let payloadEnd = payloadStart + meta.compressedSize
        guard payloadStart >= 0 && payloadEnd <= archiveData.count else { return nil }

        if meta.compressionMethod == 0 {
            return archiveData.subdata(in: payloadStart..<payloadEnd)
        }
        guard meta.compressionMethod == 8, meta.compressedSize > 0 else { return nil }
        return archiveData.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Data? in
            guard let base = input.bindMemory(to: Bytef.self).baseAddress else { return nil }
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
            defer { inflateEnd(&stream) }
            stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: payloadStart))
            stream.avail_in = uInt(meta.compressedSize)

            // Grow only after actual output fills the buffer. A bad ZIP size alone must
            // not allocate gigabytes, and compressed images need no second input copy.
            let limit = meta.uncompressedSize + 1
            var output = Data(count: min(limit, 64 * 1024))
            while !Task.isCancelled {
                let written = Int(stream.total_out)
                let status = output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Int32 in
                    stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress?.advanced(by: written)
                    stream.avail_out = uInt(buffer.count - written)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                if status == Z_STREAM_END, Int(stream.total_out) == meta.uncompressedSize {
                    output.count = meta.uncompressedSize
                    return output
                }
                guard status == Z_OK, stream.avail_out == 0, output.count < limit else { return nil }
                output.count = min(limit, output.count * 2)
            }
            return nil
        }
    }

    public func extractImage(at rawPath: String) -> NSImage? {
        guard let data = extractData(at: rawPath) else { return nil }
        return NSImage(data: data)
    }

    /// Decode embedded photographs at the displayed resolution. The original compressed
    /// data is temporary; neither the renderer nor its cache retains full-resolution pixels.
    public func extractImage(at rawPath: String, maxPixelDimension: Int) -> NSImage? {
        guard let data = extractData(at: rawPath) else { return nil }
        return EPUBImageDecoder.image(data: data, maximumPixelDimension: maxPixelDimension)
    }

    /// Layout uses original oriented dimensions; decode resolution follows the final displayed size.
    public func extractImage(at rawPath: String, fitting boundingSize: CGSize) -> NSImage? {
        guard let data = extractData(at: rawPath) else { return nil }
        return EPUBImageDecoder.image(data: data, fitting: boundingSize)
    }
}

public struct EPUBBook: Sendable {
    public let title: String
    public let author: String
    public let language: String
    public let opfPath: String
    public let coverImagePath: String?
    public let sections: [EPUBSection]
    public let toc: [TOCItem]
    public let archive: EPUBArchiveReader
}

public enum NativeEPUBParser {
    private struct CachedBook {
        let book: EPUBBook
        let cost: Int
        var accessedAt: TimeInterval
    }
    private static let cacheLock = NSLock()
    private static var cachedBooks: [String: CachedBook] = [:]
    private static let cacheBudget = 32 * 1024 * 1024

    public static func purgeCachedBooks() {
        cacheLock.lock()
        cachedBooks.removeAll()
        cacheLock.unlock()
    }

    public static func parseBook(at url: URL) -> EPUBBook? {
        guard !Task.isCancelled else { return nil }
        let revision = ReaderDocumentSourceRevision.read(filePath: url.path)
        guard case let .present(size, modificationTime, inode, device) = revision else { return nil }
        let fileKey = "\(url.path)|\(size)|\(modificationTime)|\(inode)|\(device)"
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        cachedBooks = cachedBooks.filter { now - $0.value.accessedAt < 90 }
        if var hit = cachedBooks[fileKey] {
            hit.accessedAt = now
            cachedBooks[fileKey] = hit
            cacheLock.unlock()
            guard !Task.isCancelled, ReaderDocumentSourceRevision.read(filePath: url.path) == revision else { return nil }
            return hit.book
        }
        cacheLock.unlock()

        guard let archive = EPUBArchiveReader(url: url), !Task.isCancelled else { return nil }

        // 1. Parse META-INF/container.xml to locate root OPF
        var opfPath = "content.opf"
        if let containerData = archive.extractData(at: "META-INF/container.xml"),
           let cleaned = cleanXMLData(containerData) {
            let parser = ContainerXMLDelegate()
            let xml = XMLParser(data: cleaned)
            xml.delegate = parser
            _ = xml.parse()
            if let found = parser.rootFilePath, !found.isEmpty {
                opfPath = EPUBArchiveReader.normalizeArchivePath(found)
            }
        } else if let fallbackOPF = archive.allPaths.first(where: { $0.lowercased().hasSuffix(".opf") }) {
            opfPath = fallbackOPF
        }

        guard !Task.isCancelled else { return nil }
        // 2. Parse .opf metadata, manifest, and spine
        let opfDelegate = OPFXMLDelegate()
        if let opfData = archive.extractData(at: opfPath),
           let cleanedOPF = cleanXMLData(opfData) {
            let xml = XMLParser(data: cleanedOPF)
            xml.delegate = opfDelegate
            _ = xml.parse()
        }

        guard !Task.isCancelled else { return nil }
        let resolvedTitle = opfDelegate.title.isEmpty
            ? url.deletingPathExtension().lastPathComponent
            : opfDelegate.title
        let resolvedAuthor = opfDelegate.creator

        // Resolve cover image archive path if available (verify image mediaType so Calibre XHTML covers aren't misread as images)
        var coverArchivePath: String? = nil
        if let coverID = opfDelegate.coverItemID,
           let item = opfDelegate.manifest[coverID],
           item.mediaType.hasPrefix("image/") {
            coverArchivePath = EPUBArchiveReader.resolveRelativePath(item.href, relativeTo: opfPath)
        } else if let imgItem = opfDelegate.manifest.values.first(where: {
            $0.mediaType.hasPrefix("image/") && ($0.properties.contains("cover-image") || $0.id.lowercased().contains("cover"))
        }) {
            coverArchivePath = EPUBArchiveReader.resolveRelativePath(imgItem.href, relativeTo: opfPath)
        }

        // 3. Build spine-ordered sections
        var spineHrefs: [(id: String, archivePath: String)] = []
        for idref in opfDelegate.spineIDRefs {
            guard !Task.isCancelled else { return nil }
            if let item = opfDelegate.manifest[idref],
               item.mediaType.contains("html") || item.href.lowercased().hasSuffix(".xhtml") || item.href.lowercased().hasSuffix(".html") || item.href.lowercased().hasSuffix(".htm") {
                let path = EPUBArchiveReader.resolveRelativePath(item.href, relativeTo: opfPath)
                spineHrefs.append((idref, path))
            }
        }
        if spineHrefs.isEmpty {
            let htmlPaths = archive.allPaths.filter {
                let l = $0.lowercased()
                return l.hasSuffix(".xhtml") || l.hasSuffix(".html") || l.hasSuffix(".htm")
            }
            spineHrefs = htmlPaths.enumerated().map { ("sec_\($0.offset)", $0.element) }
        }

        var pathToSectionIndex: [String: Int] = [:]
        for (idx, entry) in spineHrefs.enumerated() {
            pathToSectionIndex[entry.archivePath] = idx
            pathToSectionIndex[entry.archivePath.lowercased()] = idx
        }

        // 4. Parse NCX / EPUB3 nav TOC first so section titles can use human TOC labels
        var tocItems: [TOCItem] = []
        if let navItem = opfDelegate.manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navPath = EPUBArchiveReader.resolveRelativePath(navItem.href, relativeTo: opfPath)
            if let navData = archive.extractData(at: navPath) {
                tocItems = parseEPUB3NavTOC(data: navData, navPath: navPath, pathToSectionIndex: pathToSectionIndex)
            }
        }
        if tocItems.isEmpty {
            let ncxItem = opfDelegate.tocItemID.flatMap { opfDelegate.manifest[$0] }
                ?? opfDelegate.manifest.values.first(where: { $0.mediaType.contains("dtbncx") || $0.href.lowercased().hasSuffix(".ncx") })
            if let ncxItem {
                let ncxPath = EPUBArchiveReader.resolveRelativePath(ncxItem.href, relativeTo: opfPath)
                if let ncxData = archive.extractData(at: ncxPath),
                   let cleanedNCX = cleanXMLData(ncxData) {
                    let ncxDelegate = NCXXMLDelegate(ncxPath: ncxPath, pathToSectionIndex: pathToSectionIndex)
                    let xml = XMLParser(data: cleanedNCX)
                    xml.delegate = ncxDelegate
                    _ = xml.parse()
                    tocItems = ncxDelegate.rootItems
                }
            }
        }

        guard !Task.isCancelled else { return nil }
        var tocTitleBySection: [Int: String] = [:]
        func indexTOCTitles(_ items: [TOCItem]) {
            for item in items {
                if item.pageIndex >= 0 && tocTitleBySection[item.pageIndex] == nil && !item.title.isEmpty {
                    tocTitleBySection[item.pageIndex] = item.title
                }
                indexTOCTitles(item.children)
            }
        }
        indexTOCTitles(tocItems)

        // 5. Parse each XHTML section into native structured blocks
        struct RawParsedSpine {
            let rawIdx: Int
            let id: String
            let archivePath: String
            let headingTitle: String?
            let headTagTitle: String?
            let blocks: [EPUBContentBlock]
            let anchorTextByID: [String: String]
        }

        var rawSections: [RawParsedSpine] = []
        var headTitleCounts: [String: Int] = [:]

        for (rawIdx, item) in spineHrefs.enumerated() {
            guard !Task.isCancelled else { return nil }
            guard let htmlData = archive.extractData(at: item.archivePath) else { continue }
            let htmlString = String(data: htmlData, encoding: .utf8)
                ?? String(data: htmlData, encoding: .utf16)
                ?? String(data: htmlData, encoding: .isoLatin1)
                ?? ""
            let parsed = parseXHTMLSectionWithAnchors(html: htmlString, sectionArchivePath: item.archivePath)
            guard !Task.isCancelled else { return nil }
            if let ht = parsed.headTagTitle {
                headTitleCounts[ht, default: 0] += 1
            }
            rawSections.append(RawParsedSpine(
                rawIdx: rawIdx,
                id: item.id,
                archivePath: item.archivePath,
                headingTitle: parsed.headingTitle,
                headTagTitle: parsed.headTagTitle,
                blocks: parsed.blocks,
                anchorTextByID: parsed.anchorTextByID
            ))
        }

        var builtSections: [EPUBSection] = []
        var rawToBuiltSectionIndex: [Int: Int] = [:]
        var activeChapterTitle: String? = nil

        for entry in rawSections {
            guard !Task.isCancelled else { return nil }
            let secIndex = builtSections.count
            rawToBuiltSectionIndex[entry.rawIdx] = secIndex

            if let explicitTOC = tocTitleBySection[entry.rawIdx] {
                activeChapterTitle = explicitTOC
            } else if let heading = entry.headingTitle, heading.count <= 64 {
                activeChapterTitle = heading
            }

            let nonBoilerplateHeadTitle: String? = {
                guard let ht = entry.headTagTitle, (headTitleCounts[ht] ?? 0) < 3 else { return nil }
                return ht
            }()

            let sectionTitle = tocTitleBySection[entry.rawIdx]
                ?? entry.headingTitle
                ?? nonBoilerplateHeadTitle
                ?? activeChapterTitle
                ?? "第 \(secIndex + 1) 节"

            let plain = entry.blocks
                .map(\.plainText)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n\n")

            builtSections.append(EPUBSection(
                id: entry.id,
                index: secIndex,
                title: sectionTitle,
                archivePath: entry.archivePath,
                blocks: entry.blocks,
                plainText: plain,
                anchorTextByID: entry.anchorTextByID
            ))
        }

        // Missing spine files compact section indices. Retain useful parent labels,
        // but never route an unresolved leaf to an unrelated first chapter.
        func remapTOC(_ items: [TOCItem]) -> [TOCItem] {
            var result: [TOCItem] = []
            for item in items {
                guard !Task.isCancelled else { return [] }
                let children = remapTOC(item.children)
                guard let pageIndex = rawToBuiltSectionIndex[item.pageIndex] ?? children.first?.pageIndex else { continue }
                var remapped = item
                remapped.pageIndex = pageIndex
                remapped.children = children
                result.append(remapped)
            }
            return result
        }
        tocItems = remapTOC(tocItems)
        guard !Task.isCancelled else { return nil }
        if tocItems.isEmpty {
            tocItems = builtSections.map {
                TOCItem(title: $0.title, pageIndex: $0.index, level: 0)
            }
        }

        let book = EPUBBook(
            title: resolvedTitle,
            author: resolvedAuthor,
            language: opfDelegate.language,
            opfPath: opfPath,
            coverImagePath: coverArchivePath,
            sections: builtSections,
            toc: tocItems,
            archive: archive
        )

        guard !Task.isCancelled, ReaderDocumentSourceRevision.read(filePath: url.path) == revision else { return nil }
        let cost = estimatedCacheCost(sections: builtSections, archiveSize: Int(clamping: size))
        guard !Task.isCancelled else { return nil }
        cacheLock.lock()
        if cost <= cacheBudget {
            cachedBooks[fileKey] = CachedBook(book: book, cost: cost, accessedAt: now)
            while cachedBooks.count > 3 || cachedBooks.values.reduce(0, { $0 + $1.cost }) > cacheBudget {
                guard let oldest = cachedBooks.min(by: { $0.value.accessedAt < $1.value.accessedAt })?.key else { break }
                cachedBooks.removeValue(forKey: oldest)
            }
        }
        cacheLock.unlock()

        return book
    }

    /// Count retained block/run/anchor storage as well as text; image-only chapters
    /// otherwise appeared nearly free. Saturate at the admission budget.
    private static func estimatedCacheCost(sections: [EPUBSection], archiveSize: Int) -> Int {
        var cost = max(0, archiveSize)
        func add(_ amount: Int) -> Bool {
            guard cost <= cacheBudget, amount <= cacheBudget - cost else { return false }
            cost += amount
            return true
        }
        guard cost <= cacheBudget else { return cacheBudget + 1 }
        for section in sections {
            guard !Task.isCancelled else { return cacheBudget + 1 }
            guard add(256), add(section.id.utf8.count), add(section.title.utf8.count),
                  add(section.archivePath.utf8.count), add(section.plainText.utf8.count) else { return cacheBudget + 1 }
            for block in section.blocks {
                guard add(128), add(block.id.utf8.count) else { return cacheBudget + 1 }
                if case .image(let path, let alt) = block.kind {
                    guard add(path.utf8.count), add(alt.utf8.count) else { return cacheBudget + 1 }
                }
                for run in block.runs {
                    guard add(96), add(run.text.utf8.count), add(run.linkHref?.utf8.count ?? 0) else { return cacheBudget + 1 }
                }
            }
            for (anchor, text) in section.anchorTextByID {
                guard add(96), add(anchor.utf8.count), add(text.utf8.count) else { return cacheBudget + 1 }
            }
        }
        return cost
    }

    // MARK: - XML Hygiene & Parsers

    private static func cleanXMLData(_ data: Data) -> Data? {
        guard var str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return data
        }
        // Remove UTF-8 BOM and leading whitespace before <?xml which trips Foundation XMLParser
        str = str.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        return str.data(using: .utf8)
    }

    private static func parseEPUB3NavTOC(
        data: Data,
        navPath: String,
        pathToSectionIndex: [String: Int]
    ) -> [TOCItem] {
        guard let rawHTML = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1) else {
            return []
        }

        // Precompiled regexes hoisted once across all chapters for zero-overhead parsing.
        var html = rawHTML
        if html.contains("<!--") {
            html = Self.xmlCommentRegex.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: "")
        }
        if html.range(of: "<script", options: .caseInsensitive) != nil {
            html = Self.scriptBlockRegex.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: "")
        }
        if html.range(of: "<style", options: .caseInsensitive) != nil {
            html = Self.styleBlockRegex.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: "")
        }

        guard let scopedHTML = extractScopedTOCNavHTML(from: html) else {
            return []
        }

        let tokenRx = Self.navTOCTokenRegex

        let normalizedNavPath = navPath.lowercased()
        let nsScoped = scopedHTML as NSString
        let matches = tokenRx.matches(in: scopedHTML, range: NSRange(location: 0, length: nsScoped.length))

        var listDepth = 0
        var flatEntries: [(title: String, pageIndex: Int, level: Int)] = []

        for m in matches {
            guard !Task.isCancelled else { return [] }
            if m.range(at: 2).location != NSNotFound {
                let fullTag = nsScoped.substring(with: m.range).trimmingCharacters(in: .whitespacesAndNewlines)
                let isClosing = m.range(at: 1).length > 0
                if isClosing {
                    listDepth = max(0, listDepth - 1)
                } else if !fullTag.hasSuffix("/>") {
                    listDepth += 1
                }
                continue
            }

            guard m.range(at: 3).location != NSNotFound,
                  m.range(at: 4).location != NSNotFound else {
                continue
            }

            let rawHref = decodeHTMLEntities(nsScoped.substring(with: m.range(at: 3)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerHref = rawHref.lowercased()
            if rawHref.isEmpty
                || lowerHref.hasPrefix("http://")
                || lowerHref.hasPrefix("https://")
                || lowerHref.hasPrefix("mailto:")
                || lowerHref.hasPrefix("javascript:") {
                continue
            }

            let resolved = EPUBArchiveReader.resolveRelativePath(rawHref, relativeTo: navPath)
            if resolved.isEmpty || (resolved.lowercased() == normalizedNavPath
                && pathToSectionIndex[resolved] == nil && pathToSectionIndex[resolved.lowercased()] == nil) {
                continue
            }

            let rawLabel = decodeHTMLEntities(stripHTMLTags(nsScoped.substring(with: m.range(at: 4))))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawLabel.isEmpty else { continue }

            let pageIdx = pathToSectionIndex[resolved] ?? pathToSectionIndex[resolved.lowercased()] ?? -1
            let rawLevel = max(0, listDepth - 1)
            flatEntries.append((title: rawLabel, pageIndex: pageIdx, level: rawLevel))
        }

        guard !flatEntries.isEmpty else { return [] }
        let baseLevel = flatEntries.map(\.level).min() ?? 0

        var roots: [TOCItem] = []
        var stack: [TOCItem] = []

        func flushTopIntoParent() {
            guard let top = stack.popLast() else { return }
            if var parent = stack.popLast() {
                parent.children.append(top)
                stack.append(parent)
            } else {
                roots.append(top)
            }
        }

        for entry in flatEntries {
            let normLevel = max(0, entry.level - baseLevel)
            let item = TOCItem(title: entry.title, pageIndex: entry.pageIndex, level: normLevel)
            while let last = stack.last, last.level >= item.level {
                flushTopIntoParent()
            }
            stack.append(item)
        }
        while !stack.isEmpty {
            flushTopIntoParent()
        }
        return roots
    }

    private static func extractScopedTOCNavHTML(from html: String) -> String? {
        struct ScannedNavBlock {
            let attrs: String
            let innerRange: NSRange
            let outerRange: NSRange
            let isExplicitTOC: Bool
            let isExcludedNav: Bool
        }

        let navTagRx = Self.navTagRegex
        let ns = html as NSString
        let tagMatches = navTagRx.matches(in: html, range: NSRange(location: 0, length: ns.length))
        if tagMatches.isEmpty {
            return html
        }

        func parseNavClassification(_ attrs: String) -> (isExplicitTOC: Bool, isExcludedNav: Bool) {
            var typeTokens = Set<String>()
            var roleTokens = Set<String>()
            let nsAttrs = attrs as NSString
            let attrRange = NSRange(location: 0, length: nsAttrs.length)

            for m in Self.navTypeAttrRegex.matches(in: attrs, range: attrRange) where m.range(at: 1).location != NSNotFound {
                let val = nsAttrs.substring(with: m.range(at: 1)).lowercased()
                for tok in val.components(separatedBy: .whitespacesAndNewlines) where !tok.isEmpty {
                    typeTokens.insert(tok)
                }
            }
            for m in Self.navRoleAttrRegex.matches(in: attrs, range: attrRange) where m.range(at: 1).location != NSNotFound {
                let val = nsAttrs.substring(with: m.range(at: 1)).lowercased()
                for tok in val.components(separatedBy: .whitespacesAndNewlines) where !tok.isEmpty {
                    roleTokens.insert(tok)
                }
            }

            let isTOC = typeTokens.contains("toc") || roleTokens.contains("doc-toc")
            let excludedTypes: Set<String> = ["landmarks", "page-list", "loi", "lot", "loa", "lov"]
            let excludedRoles: Set<String> = ["doc-landmarks", "doc-pagelist"]
            let isExcluded = !isTOC && (!typeTokens.isDisjoint(with: excludedTypes) || !roleTokens.isDisjoint(with: excludedRoles))
            return (isTOC, isExcluded)
        }

        var openStack: [(attrs: String, contentStart: Int, outerStart: Int)] = []
        var completed: [ScannedNavBlock] = []

        for m in tagMatches {
            let isClosing = m.range(at: 1).length > 0
            let attrs = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
            if isClosing {
                if let opened = openStack.popLast() {
                    let innerLen = max(0, m.range.location - opened.contentStart)
                    let outerLen = max(0, (m.range.location + m.range.length) - opened.outerStart)
                    let cls = parseNavClassification(opened.attrs)
                    completed.append(ScannedNavBlock(
                        attrs: opened.attrs,
                        innerRange: NSRange(location: opened.contentStart, length: innerLen),
                        outerRange: NSRange(location: opened.outerStart, length: outerLen),
                        isExplicitTOC: cls.isExplicitTOC,
                        isExcludedNav: cls.isExcludedNav
                    ))
                }
            } else {
                let trimmedAttrs = attrs.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedAttrs.hasSuffix("/") {
                    openStack.append((
                        attrs: attrs,
                        contentStart: m.range.location + m.range.length,
                        outerStart: m.range.location
                    ))
                }
            }
        }

        // Handle unclosed <nav> gracefully if malformed HTML omitted </nav>
        while let unclosed = openStack.popLast() {
            let cls = parseNavClassification(unclosed.attrs)
            completed.append(ScannedNavBlock(
                attrs: unclosed.attrs,
                innerRange: NSRange(location: unclosed.contentStart, length: max(0, ns.length - unclosed.contentStart)),
                outerRange: NSRange(location: unclosed.outerStart, length: max(0, ns.length - unclosed.outerStart)),
                isExplicitTOC: cls.isExplicitTOC,
                isExcludedNav: cls.isExcludedNav
            ))
        }

        completed.sort { $0.outerRange.location < $1.outerRange.location }

        guard let chosen = completed.first(where: \.isExplicitTOC)
            ?? completed.first(where: { !$0.isExcludedNav }) else {
            return nil
        }

        // Blank out any nested excluded <nav> blocks (such as nested landmarks / page-list) inside chosen.innerRange
        let chosenStart = chosen.innerRange.location
        let chosenEnd = chosen.innerRange.location + chosen.innerRange.length
        var nestedExcluded = completed.filter { blk in
            blk.isExcludedNav
                && blk.outerRange.location >= chosenStart
                && (blk.outerRange.location + blk.outerRange.length) <= chosenEnd
        }
        nestedExcluded.sort { $0.outerRange.location > $1.outerRange.location }

        var mutableInner = ns.substring(with: chosen.innerRange) as NSString
        for sub in nestedExcluded {
            let localRange = NSRange(location: sub.outerRange.location - chosenStart, length: sub.outerRange.length)
            if localRange.location >= 0 && localRange.location + localRange.length <= mutableInner.length {
                mutableInner = mutableInner.replacingCharacters(in: localRange, with: "") as NSString
            }
        }
        return mutableInner as String
    }

    // MARK: - Tolerant Native XHTML Tokenizer -> Structured Blocks

    public static func parseXHTMLSection(
        html: String,
        sectionArchivePath: String
    ) -> (headingTitle: String?, headTagTitle: String?, blocks: [EPUBContentBlock]) {
        let parsed = parseXHTMLSectionWithAnchors(html: html, sectionArchivePath: sectionArchivePath)
        return (parsed.headingTitle, parsed.headTagTitle, parsed.blocks)
    }

    private static let xmlCommentRegex = try! NSRegularExpression(pattern: "<!--.*?-->", options: [.dotMatchesLineSeparators])
    private static let scriptBlockRegex = try! NSRegularExpression(pattern: "<script\\b[^>]*>.*?</script>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let styleBlockRegex = try! NSRegularExpression(pattern: "<style\\b[^>]*>(.*?)</style>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let cssRuleRegex = try! NSRegularExpression(pattern: "([^{}]+)\\{([^{}]*)\\}", options: [.dotMatchesLineSeparators])
    private static let cssClassTokenRegex = try! NSRegularExpression(pattern: "\\.([a-zA-Z_-][a-zA-Z0-9_-]*)", options: [])
    private static let titleTagRegex = try! NSRegularExpression(pattern: "<title\\b[^>]*>(.*?)</title>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let headBlockRegex = try! NSRegularExpression(pattern: "<head\\b[^>]*>.*?</head>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let navTagRegex = try! NSRegularExpression(pattern: #"<(/?)nav\b([^>]*)>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let navTypeAttrRegex = try! NSRegularExpression(pattern: #"(?:[a-z0-9_-]+:)?type\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive])
    private static let navRoleAttrRegex = try! NSRegularExpression(pattern: #"\brole\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive])
    private static let navTOCTokenRegex = try! NSRegularExpression(pattern: #"<(/?)(ol|ul)\b[^>]*>|<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    private static func parseXHTMLSectionWithAnchors(
        html: String,
        sectionArchivePath: String
    ) -> (headingTitle: String?, headTagTitle: String?, blocks: [EPUBContentBlock], anchorTextByID: [String: String]) {
        guard !Task.isCancelled else { return (nil, nil, [], [:]) }
        // Extract class-based `display: none` CSS selectors from `<style>` blocks before stripping `<style>`.
        var hiddenCSSClasses: Set<String> = []
        let hasStyleBlock = html.range(of: "<style", options: .caseInsensitive) != nil
        if hasStyleBlock {
            let fullNS = html as NSString
            let styleMatches = styleBlockRegex.matches(in: html, range: NSRange(location: 0, length: fullNS.length))
            for sm in styleMatches {
                let css = fullNS.substring(with: sm.range(at: 1))
                guard css.range(of: "display", options: .caseInsensitive) != nil else { continue }
                let cssNS = css as NSString
                for rm in cssRuleRegex.matches(in: css, range: NSRange(location: 0, length: cssNS.length)) {
                    let decls = cssNS.substring(with: rm.range(at: 2)).lowercased().replacingOccurrences(of: " ", with: "")
                    guard decls.contains("display:none") else { continue }
                    let selectorList = cssNS.substring(with: rm.range(at: 1))
                    for sel in selectorList.split(separator: ",") {
                        let s = sel.trimmingCharacters(in: .whitespacesAndNewlines)
                        // Match simple class selectors like `.hidden`, `div.hidden`, `p.note-hidden` (avoid descendant combinators).
                        guard !s.contains(" ") && !s.contains(">") && !s.contains("+") && !s.contains("~") else { continue }
                        let sNS = s as NSString
                        for cm in cssClassTokenRegex.matches(in: s, range: NSRange(location: 0, length: sNS.length)) {
                            hiddenCSSClasses.insert(sNS.substring(with: cm.range(at: 1)).lowercased())
                        }
                    }
                }
            }
        }

        // Strip <head>...</head>, <style>...</style>, <script>...</script>, and XML comments
        var cleaned = html
        if cleaned.range(of: "<script", options: .caseInsensitive) != nil {
            cleaned = scriptBlockRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: "")
        }
        if hasStyleBlock {
            cleaned = styleBlockRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: "")
        }
        var docTitle: String? = nil
        if cleaned.range(of: "<title", options: .caseInsensitive) != nil,
           let match = titleTagRegex.firstMatch(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length)) {
            let t = decodeHTMLEntities(stripHTMLTags((cleaned as NSString).substring(with: match.range(at: 1)))).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && t.lowercased() != "unknown" {
                docTitle = t
            }
        }
        if cleaned.range(of: "<head", options: .caseInsensitive) != nil {
            cleaned = headBlockRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: "")
        }
        if cleaned.contains("<!--") {
            cleaned = xmlCommentRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: "")
        }

        var blocks: [EPUBContentBlock] = []
        var currentRuns: [EPUBInlineRun] = []
        var currentKind: EPUBBlockKind = .paragraph
        var boldDepth = 0
        var italicDepth = 0
        var codeDepth = 0
        var underlineDepth = 0
        var strikethroughDepth = 0
        var superscriptDepth = 0
        var subscriptDepth = 0
        var smallDepth = 0
        var blockquoteDepth = 0
        var inPreBlock = false
        var listStack: [(ordered: Bool, nextIndex: Int)] = []
        var listItemStack: [EPUBBlockKind] = []
        var listItemHasContent: [Bool] = []
        var activeHref: String? = nil
        var firstHeadingTitle: String? = nil
        var anchorTextByID: [String: String] = [:]
        var pendingAnchorIDs: Set<String> = []
        var activeAnchorText: [String: String] = [:]
        // Container-scoped anchors (e.g. `<div id="note10"><p>P1</p><p>P2</p></div>`, `<aside epub:type="footnote" id="fn1">`)
        // persist across child block flushes until their closing tag so multi-paragraph footnotes are never truncated.
        var activeContainerAnchors: [(id: String, tagName: String, depth: Int)] = []
        let anchorTextLimit = 1200

        func recordAnchorText(_ text: String) {
            guard !pendingAnchorIDs.isEmpty || !activeAnchorText.isEmpty else { return }
            if !pendingAnchorIDs.isEmpty, text.utf8.contains(where: { $0 > 0x20 }) {
                for id in pendingAnchorIDs { activeAnchorText[id] = "" }
                pendingAnchorIDs.removeAll(keepingCapacity: true)
            }
            guard !activeAnchorText.isEmpty else { return }
            for id in Array(activeAnchorText.keys) {
                let current = activeAnchorText[id] ?? ""
                let remaining = max(0, anchorTextLimit - current.count)
                if remaining <= 0 { continue }
                let collected = current + String(text.prefix(remaining))
                activeAnchorText[id] = collected
            }
        }

        func appendAnchorParagraphBreak() {
            guard !activeContainerAnchors.isEmpty else { return }
            for container in activeContainerAnchors {
                if let current = activeAnchorText[container.id],
                   current.utf8.contains(where: { $0 > 0x20 }),
                   !current.hasSuffix("\n") {
                    activeAnchorText[container.id] = current + "\n"
                }
            }
        }

        func finishAnchorText(includeContainerIDs: Bool = false) {
            guard !activeAnchorText.isEmpty else { return }
            let containerIDSet: Set<String> = (!includeContainerIDs && !activeContainerAnchors.isEmpty)
                ? Set(activeContainerAnchors.map(\.id))
                : []
            for (id, text) in activeAnchorText {
                if !includeContainerIDs && containerIDSet.contains(id) { continue }
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { anchorTextByID[id] = clean }
                activeAnchorText.removeValue(forKey: id)
            }
        }

        func contextualKind() -> EPUBBlockKind {
            if inPreBlock { return .codeBlock }
            if let item = listItemStack.last { return item }
            if blockquoteDepth > 0 { return .blockquote }
            return .paragraph
        }

        func flushBlock() {
            finishAnchorText()
            let kind = currentKind
            guard !currentRuns.isEmpty else {
                currentKind = contextualKind()
                return
            }
            let merged = coalesceRuns(currentRuns, preserveWhitespace: inPreBlock)
            currentRuns.removeAll(keepingCapacity: true)
            currentKind = contextualKind()
            guard !merged.isEmpty else { return }
            var hasNonWhitespace = false
            for r in merged {
                if r.text.utf8.contains(where: { $0 > 0x20 }) {
                    hasNonWhitespace = true
                    break
                }
            }
            guard hasNonWhitespace else { return }
            if case .heading = kind, firstHeadingTitle == nil {
                let combined = merged.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if !combined.isEmpty {
                    firstHeadingTitle = combined
                }
            }
            var continuation = false
            if case .listItem = kind, !listItemHasContent.isEmpty {
                continuation = listItemHasContent[listItemHasContent.count - 1]
                listItemHasContent[listItemHasContent.count - 1] = true
            }
            blocks.append(EPUBContentBlock(kind: kind, runs: merged, isListContinuation: continuation))
        }

        // Single-pass UTF-8 tokenizer (zero NSScanner / NSString / per-token regex allocations).
        let utf8 = cleaned.utf8
        let utf8End = utf8.endIndex
        var cursor = utf8.startIndex

        var hiddenTagStack: [String] = []
        var inTable = false
        var tableRows: [[String]] = []
        var tableHeaderRowCount = 0
        var currentTableRow: [String] = []
        var currentRowHasHeaderCell = false
        var currentTableCellText = ""
        var inTableCell = false

        func flushTableCellIfNeeded() {
            guard inTableCell else { return }
            currentTableRow.append(currentTableCellText.trimmingCharacters(in: .whitespacesAndNewlines))
            currentTableCellText = ""
            inTableCell = false
        }

        func flushTableRowIfNeeded() {
            flushTableCellIfNeeded()
            guard !currentTableRow.isEmpty else { return }
            if currentRowHasHeaderCell && tableRows.count == tableHeaderRowCount {
                tableHeaderRowCount += 1
            }
            tableRows.append(currentTableRow)
            currentTableRow.removeAll(keepingCapacity: true)
            currentRowHasHeaderCell = false
        }

        func flushTableIfNeeded() {
            flushTableRowIfNeeded()
            if !tableRows.isEmpty {
                blocks.append(EPUBContentBlock(kind: .table(rows: tableRows, headerRowCount: tableHeaderRowCount)))
            }
            tableRows.removeAll(keepingCapacity: true)
            tableHeaderRowCount = 0
            inTable = false
        }

        let containerAnchorTags: Set<String> = ["div", "aside", "li", "section", "p", "dd", "blockquote", "article"]
        var tokenIteration = 0

        while cursor < utf8End {
            tokenIteration &+= 1
            if (tokenIteration & 63) == 0, Task.isCancelled {
                return (nil, nil, [], [:])
            }

            // Scan text slice up to next `<`
            var ltIdx = cursor
            while ltIdx < utf8End && utf8[ltIdx] != 0x3C {
                utf8.formIndex(after: &ltIdx)
            }
            if ltIdx > cursor {
                let textPart = String(cleaned[cursor..<ltIdx])
                let decoded = decodeHTMLEntities(textPart)
                let normalized = inPreBlock ? decoded : collapseHTMLASCIIWhitespace(decoded)
                if !normalized.isEmpty {
                    if hiddenTagStack.isEmpty {
                        recordAnchorText(normalized)
                        if inTable && inTableCell {
                            currentTableCellText += normalized
                        } else if !inTable {
                            currentRuns.append(EPUBInlineRun(
                                text: normalized,
                                isBold: boldDepth > 0,
                                isItalic: italicDepth > 0,
                                isCode: codeDepth > 0 || inPreBlock,
                                isUnderline: underlineDepth > 0,
                                linkHref: activeHref,
                                isStrikethrough: strikethroughDepth > 0,
                                fontScale: superscriptDepth > 0 || subscriptDepth > 0 ? 0.75 : (smallDepth > 0 ? 0.85 : 1),
                                baselineShift: superscriptDepth > 0 ? 0.35 : (subscriptDepth > 0 ? -0.2 : 0)
                            ))
                        }
                    } else if !activeContainerAnchors.isEmpty {
                        // Even inside hidden `<aside epub:type="footnote" id="...">`, preserve footnote text for preview popovers.
                        recordAnchorText(normalized)
                    }
                }
            }

            guard ltIdx < utf8End else { break }
            let tagStart = utf8.index(after: ltIdx)
            var gtIdx = tagStart
            var quote: UInt8 = 0
            var foundEnd = false
            while gtIdx < utf8End {
                let b = utf8[gtIdx]
                if quote != 0 {
                    if b == quote { quote = 0 }
                } else if b == 0x22 || b == 0x27 {
                    quote = b
                } else if b == 0x3E {
                    foundEnd = true
                    break
                }
                utf8.formIndex(after: &gtIdx)
            }
            guard foundEnd else { break }
            cursor = utf8.index(after: gtIdx)

            // Trim ASCII whitespace around raw tag content
            var tStart = tagStart
            var tEnd = gtIdx
            while tStart < tEnd && isASCIIWhitespace(utf8[tStart]) { utf8.formIndex(after: &tStart) }
            while tEnd > tStart && isASCIIWhitespace(utf8[utf8.index(before: tEnd)]) { utf8.formIndex(before: &tEnd) }
            guard tStart < tEnd else { continue }
            let firstByte = utf8[tStart]
            if firstByte == 0x3F || firstByte == 0x21 { continue } // `?` or `!`

            let isClosing = firstByte == 0x2F // `/`
            let isSelfClosing = utf8[utf8.index(before: tEnd)] == 0x2F

            // Trim `/` and whitespace on both ends of tag body
            var bStart = tStart
            var bEnd = tEnd
            while bStart < bEnd && utf8[bStart] == 0x2F { utf8.formIndex(after: &bStart) }
            while bEnd > bStart && utf8[utf8.index(before: bEnd)] == 0x2F { utf8.formIndex(before: &bEnd) }
            while bStart < bEnd && isASCIIWhitespace(utf8[bStart]) { utf8.formIndex(after: &bStart) }
            while bEnd > bStart && isASCIIWhitespace(utf8[utf8.index(before: bEnd)]) { utf8.formIndex(before: &bEnd) }
            guard bStart < bEnd else { continue }

            // Extract tag name (after optional XML namespace `:`, lowercased ASCII) and remaining attribute slice
            var nameEnd = bStart
            var lastColon: String.UTF8View.Index? = nil
            while nameEnd < bEnd && !isASCIIWhitespace(utf8[nameEnd]) {
                if utf8[nameEnd] == 0x3A { lastColon = nameEnd }
                utf8.formIndex(after: &nameEnd)
            }
            let localNameStart = lastColon.map { utf8.index(after: $0) } ?? bStart
            let tagName = asciiLowercasedString(in: utf8, from: localNameStart, to: nameEnd)

            // Track container-scoped anchor depth (including inside hidden footnote `<aside>` elements).
            if !activeContainerAnchors.isEmpty {
                for idx in stride(from: activeContainerAnchors.count - 1, through: 0, by: -1) {
                    if activeContainerAnchors[idx].tagName == tagName {
                        if isClosing {
                            activeContainerAnchors[idx].depth -= 1
                            if activeContainerAnchors[idx].depth <= 0 {
                                let closedID = activeContainerAnchors[idx].id
                                activeContainerAnchors.remove(at: idx)
                                if let text = activeAnchorText.removeValue(forKey: closedID) {
                                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !clean.isEmpty { anchorTextByID[closedID] = clean }
                                }
                            }
                        } else if !isSelfClosing {
                            activeContainerAnchors[idx].depth += 1
                        }
                    }
                }
                if isClosing && (tagName == "p" || tagName == "div" || tagName == "li" || tagName == "br") {
                    appendAnchorParagraphBreak()
                }
            }

            if !hiddenTagStack.isEmpty {
                if isClosing, let last = hiddenTagStack.last, last == tagName {
                    hiddenTagStack.removeLast()
                } else if !isClosing && !isSelfClosing && hiddenTagStack.last == tagName {
                    hiddenTagStack.append(tagName)
                }
                continue
            }

            // Parse tag attributes once in a single stack-allocated pass only when attributes exist.
            let attrs: ParsedXHTMLAttributes = (!isClosing && nameEnd < bEnd)
                ? parseTagAttributes(in: cleaned, from: nameEnd, to: bEnd)
                : ParsedXHTMLAttributes()

            // Register anchors BEFORE checking `display:none` so hidden EPUB3 `<aside epub:type="footnote" id="...">` still populates `anchorTextByID`.
            if !isClosing {
                @inline(__always)
                func registerAnchor(_ rawAnchor: Substring?) {
                    guard let rawAnchor, !rawAnchor.isEmpty else { return }
                    let anchor = decodeHTMLEntities(String(rawAnchor))
                    if !anchor.isEmpty && anchorTextByID[anchor] == nil && activeAnchorText[anchor] == nil {
                        pendingAnchorIDs.insert(anchor)
                        if !isSelfClosing && containerAnchorTags.contains(tagName) {
                            activeContainerAnchors.append((id: anchor, tagName: tagName, depth: 1))
                        }
                    }
                }
                registerAnchor(attrs.id)
                registerAnchor(attrs.xmlID)
                if tagName == "a" { registerAnchor(attrs.name) }
            }

            if !isClosing && !isSelfClosing {
                var isHidden = attrs.hasHidden
                if !isHidden, let styleSub = attrs.style, !styleSub.isEmpty {
                    let styleNormalized = String(styleSub).lowercased().replacingOccurrences(of: " ", with: "")
                    if styleNormalized.contains("display:none") { isHidden = true }
                }
                if !isHidden, !hiddenCSSClasses.isEmpty, let classSub = attrs.cssClass {
                    for token in classSub.split(whereSeparator: { $0.isWhitespace }) {
                        if hiddenCSSClasses.contains(token.lowercased()) {
                            isHidden = true
                            break
                        }
                    }
                }
                if isHidden {
                    hiddenTagStack.append(tagName)
                    continue
                }
            }

            switch tagName {
            case "table":
                flushBlock()
                if isClosing {
                    flushTableIfNeeded()
                } else if !isSelfClosing {
                    inTable = true
                    tableRows.removeAll(keepingCapacity: true)
                    tableHeaderRowCount = 0
                    currentTableRow.removeAll(keepingCapacity: true)
                    currentRowHasHeaderCell = false
                    currentTableCellText = ""
                    inTableCell = false
                }
            case "tr":
                if inTable {
                    flushTableRowIfNeeded()
                } else {
                    flushBlock()
                }
            case "h1", "h2", "h3", "h4", "h5", "h6":
                let level = Int(tagName.utf8.dropFirst().first.map { $0 - 0x30 } ?? 2)
                if isClosing {
                    flushBlock()
                } else {
                    flushBlock()
                    currentKind = .heading(level: level)
                }
            case "p", "div", "section", "article", "header", "footer", "figure", "figcaption", "dt", "dd", "aside", "nav", "main", "thead", "tbody", "tfoot":
                if !inTable {
                    flushBlock()
                }
            case "blockquote":
                flushBlock()
                blockquoteDepth = max(0, blockquoteDepth + (isClosing ? -1 : 1))
                currentKind = contextualKind()
            case "pre":
                flushBlock()
                inPreBlock = !isClosing
                currentKind = contextualKind()
            case "br":
                recordAnchorText("\n")
                currentRuns.append(EPUBInlineRun(text: "\n"))
            case "hr":
                flushBlock()
                blocks.append(EPUBContentBlock(kind: .horizontalRule))
            case "ul":
                flushBlock()
                if isClosing {
                    if !listStack.isEmpty { listStack.removeLast() }
                } else {
                    listStack.append((ordered: false, nextIndex: 1))
                }
            case "ol":
                flushBlock()
                if isClosing {
                    if !listStack.isEmpty { listStack.removeLast() }
                } else {
                    let start = attrs.start.flatMap { Int($0) } ?? 1
                    listStack.append((ordered: true, nextIndex: start))
                }
            case "li":
                flushBlock()
                if isClosing {
                    if !listItemStack.isEmpty { listItemStack.removeLast() }
                    if !listItemHasContent.isEmpty { listItemHasContent.removeLast() }
                } else {
                    let item: EPUBBlockKind
                    if !listStack.isEmpty {
                        let lastIdx = listStack.count - 1
                        let info = listStack[lastIdx]
                        let index = attrs.value.flatMap { Int($0) } ?? info.nextIndex
                        listStack[lastIdx].nextIndex = index == Int.max ? index : index + 1
                        item = .listItem(ordered: info.ordered, index: index, depth: lastIdx)
                    } else {
                        item = .listItem(ordered: false, index: 1, depth: 0)
                    }
                    listItemStack.append(item)
                    listItemHasContent.append(false)
                }
                currentKind = contextualKind()
            case "b", "strong":
                boldDepth = max(0, boldDepth + (isClosing ? -1 : 1))
            case "th":
                if inTable {
                    if isClosing {
                        flushTableCellIfNeeded()
                    } else {
                        flushTableCellIfNeeded()
                        inTableCell = true
                        currentRowHasHeaderCell = true
                        currentTableCellText = ""
                    }
                } else {
                    boldDepth = max(0, boldDepth + (isClosing ? -1 : 1))
                    if isClosing {
                        recordAnchorText("   ")
                        currentRuns.append(EPUBInlineRun(text: "   "))
                    }
                }
            case "i", "em", "cite":
                italicDepth = max(0, italicDepth + (isClosing ? -1 : 1))
            case "code", "kbd", "samp", "tt":
                codeDepth = max(0, codeDepth + (isClosing ? -1 : 1))
            case "u":
                underlineDepth = max(0, underlineDepth + (isClosing ? -1 : 1))
            case "s", "strike", "del":
                strikethroughDepth = max(0, strikethroughDepth + (isClosing ? -1 : 1))
            case "sup":
                superscriptDepth = max(0, superscriptDepth + (isClosing ? -1 : 1))
            case "sub":
                subscriptDepth = max(0, subscriptDepth + (isClosing ? -1 : 1))
            case "small", "rt":
                smallDepth = max(0, smallDepth + (isClosing ? -1 : 1))
            case "td":
                if inTable {
                    if isClosing {
                        flushTableCellIfNeeded()
                    } else {
                        flushTableCellIfNeeded()
                        inTableCell = true
                        currentTableCellText = ""
                    }
                } else if isClosing {
                    recordAnchorText("   ")
                    currentRuns.append(EPUBInlineRun(text: "   "))
                }
            case "a":
                if isClosing {
                    activeHref = nil
                } else if let href = attrs.href {
                    activeHref = decodeHTMLEntities(String(href))
                }
            case "img", "image":
                if !isClosing {
                    if let src = attrs.src ?? attrs.xlinkHref ?? attrs.href {
                        flushBlock()
                        let alt = attrs.alt.map(String.init) ?? ""
                        let decodedSrc = decodeHTMLEntities(String(src)).trimmingCharacters(in: .whitespacesAndNewlines)
                        let resolvedImg = decodedSrc.lowercased().hasPrefix("data:")
                            ? decodedSrc
                            : EPUBArchiveReader.resolveRelativePath(decodedSrc, relativeTo: sectionArchivePath)
                        blocks.append(EPUBContentBlock(kind: .image(archivePath: resolvedImg, alt: decodeHTMLEntities(alt))))
                    }
                }
            default:
                _ = isSelfClosing
            }
        }
        flushTableIfNeeded()
        flushBlock()
        finishAnchorText(includeContainerIDs: true)

        return (firstHeadingTitle, docTitle, blocks, anchorTextByID)
    }

    private struct ParsedXHTMLAttributes {
        var id: Substring? = nil
        var xmlID: Substring? = nil
        var name: Substring? = nil
        var style: Substring? = nil
        var cssClass: Substring? = nil
        var start: Substring? = nil
        var value: Substring? = nil
        var href: Substring? = nil
        var src: Substring? = nil
        var xlinkHref: Substring? = nil
        var alt: Substring? = nil
        var hasHidden: Bool = false
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
    }

    private static func asciiLowercasedString(
        in utf8: String.UTF8View,
        from start: String.UTF8View.Index,
        to end: String.UTF8View.Index
    ) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(utf8.distance(from: start, to: end))
        var idx = start
        while idx < end {
            let b = utf8[idx]
            bytes.append((b >= 0x41 && b <= 0x5A) ? (b + 32) : b)
            utf8.formIndex(after: &idx)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parseTagAttributes(
        in source: String,
        from start: String.UTF8View.Index,
        to end: String.UTF8View.Index
    ) -> ParsedXHTMLAttributes {
        var attrs = ParsedXHTMLAttributes()
        let utf8 = source.utf8
        var cursor = start
        while cursor < end {
            while cursor < end && (isASCIIWhitespace(utf8[cursor]) || utf8[cursor] == 0x2F) {
                utf8.formIndex(after: &cursor)
            }
            guard cursor < end else { break }

            let nameStart = cursor
            while cursor < end {
                let b = utf8[cursor]
                if isASCIIWhitespace(b) || b == 0x3D || b == 0x2F { break }
                utf8.formIndex(after: &cursor)
            }
            guard cursor > nameStart else {
                utf8.formIndex(after: &cursor)
                continue
            }
            let attrName = asciiLowercasedString(in: utf8, from: nameStart, to: cursor)

            while cursor < end && isASCIIWhitespace(utf8[cursor]) {
                utf8.formIndex(after: &cursor)
            }
            if cursor < end && utf8[cursor] == 0x3D {
                utf8.formIndex(after: &cursor)
                while cursor < end && isASCIIWhitespace(utf8[cursor]) {
                    utf8.formIndex(after: &cursor)
                }
                guard cursor < end else {
                    if attrName == "hidden" { attrs.hasHidden = true }
                    break
                }
                let valStart: String.UTF8View.Index
                let valEnd: String.UTF8View.Index
                let q = utf8[cursor]
                if q == 0x22 || q == 0x27 {
                    utf8.formIndex(after: &cursor)
                    valStart = cursor
                    while cursor < end && utf8[cursor] != q {
                        utf8.formIndex(after: &cursor)
                    }
                    valEnd = cursor
                    if cursor < end { utf8.formIndex(after: &cursor) }
                } else {
                    valStart = cursor
                    while cursor < end {
                        let b = utf8[cursor]
                        if isASCIIWhitespace(b) || b == 0x22 || b == 0x27 || b == 0x3D || b == 0x3C || b == 0x3E { break }
                        utf8.formIndex(after: &cursor)
                    }
                    valEnd = cursor
                }
                let val = source[valStart..<valEnd]
                switch attrName {
                case "id": if attrs.id == nil { attrs.id = val }
                case "xml:id": if attrs.xmlID == nil { attrs.xmlID = val }
                case "name": if attrs.name == nil { attrs.name = val }
                case "style": if attrs.style == nil { attrs.style = val }
                case "class": if attrs.cssClass == nil { attrs.cssClass = val }
                case "start": if attrs.start == nil { attrs.start = val }
                case "value": if attrs.value == nil { attrs.value = val }
                case "href": if attrs.href == nil { attrs.href = val }
                case "src": if attrs.src == nil { attrs.src = val }
                case "xlink:href": if attrs.xlinkHref == nil { attrs.xlinkHref = val }
                case "alt": if attrs.alt == nil { attrs.alt = val }
                case "hidden": attrs.hasHidden = true
                default: break
                }
            } else if attrName == "hidden" {
                attrs.hasHidden = true
            }
        }
        return attrs
    }

    private static func collapseHTMLASCIIWhitespace(_ s: String) -> String {
        let utf8 = s.utf8
        var needsCollapse = false
        var prevSpace = false
        for b in utf8 {
            if b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D {
                needsCollapse = true
                break
            } else if b == 0x20 {
                if prevSpace {
                    needsCollapse = true
                    break
                }
                prevSpace = true
            } else {
                prevSpace = false
            }
        }
        guard needsCollapse else { return s }
        var out: [UInt8] = []
        out.reserveCapacity(utf8.count)
        var inWS = false
        for b in utf8 {
            if isASCIIWhitespace(b) {
                if !inWS {
                    out.append(0x20)
                    inWS = true
                }
            } else {
                out.append(b)
                inWS = false
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func coalesceRuns(_ runs: [EPUBInlineRun], preserveWhitespace: Bool) -> [EPUBInlineRun] {
        guard !runs.isEmpty else { return [] }
        var out: [EPUBInlineRun] = []
        out.reserveCapacity(runs.count)
        for r in runs where !r.text.isEmpty {
            if let last = out.last,
               last.isBold == r.isBold,
               last.isItalic == r.isItalic,
               last.isCode == r.isCode,
               last.isUnderline == r.isUnderline,
               last.linkHref == r.linkHref,
               last.isStrikethrough == r.isStrikethrough,
               last.fontScale == r.fontScale,
               last.baselineShift == r.baselineShift {
                out[out.count - 1].text += r.text
            } else {
                out.append(r)
            }
        }
        if !preserveWhitespace, !out.isEmpty {
            if let firstByte = out[0].text.utf8.first, firstByte == 0x20 || firstByte == 0x09 {
                let u = out[0].text.utf8
                var start = u.startIndex
                while start < u.endIndex && (u[start] == 0x20 || u[start] == 0x09) {
                    u.formIndex(after: &start)
                }
                out[0].text = String(out[0].text[start...])
            }
            let lastIdx = out.count - 1
            if let lastByte = out[lastIdx].text.utf8.last, lastByte == 0x20 || lastByte == 0x09 {
                let u = out[lastIdx].text.utf8
                var end = u.endIndex
                while end > u.startIndex {
                    let prev = u.index(before: end)
                    if u[prev] == 0x20 || u[prev] == 0x09 {
                        end = prev
                    } else {
                        break
                    }
                }
                out[lastIdx].text = String(out[lastIdx].text[..<end])
            }
        }
        if out.allSatisfy({ !$0.text.isEmpty }) {
            return out
        }
        return out.filter { !$0.text.isEmpty }
    }

    private static func stripHTMLTags(_ s: String) -> String {
        guard s.utf8.contains(0x3C) else { return s }
        let utf8 = s.utf8
        var out: [UInt8] = []
        out.reserveCapacity(utf8.count)
        var i = utf8.startIndex
        let end = utf8.endIndex
        while i < end {
            if utf8[i] == 0x3C {
                var close = utf8.index(after: i)
                while close < end && utf8[close] != 0x3E {
                    utf8.formIndex(after: &close)
                }
                if close < end && close > utf8.index(after: i) {
                    i = utf8.index(after: close)
                    continue
                }
            }
            out.append(utf8[i])
            utf8.formIndex(after: &i)
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Decode each entity exactly once. Literal "&amp;lt;" must remain "&lt;",
    /// and NBSP must keep words joined in the native line-breaking engine.
    public static func decodeHTMLEntities(_ input: String) -> String {
        guard input.utf8.contains(0x26) else { return input }
        let utf8 = input.utf8
        let end = utf8.endIndex
        var result = ""
        var copiedUpTo = utf8.startIndex
        var cursor = utf8.startIndex
        var didReplace = false

        while cursor < end {
            if utf8[cursor] != 0x26 { // `&`
                utf8.formIndex(after: &cursor)
                continue
            }
            let entityStart = utf8.index(after: cursor)
            var scan = entityStart
            var semiIdx: String.UTF8View.Index? = nil
            var steps = 0
            while scan < end && steps < 16 {
                let b = utf8[scan]
                if b == 0x3B { // `;`
                    semiIdx = scan
                    break
                }
                if b == 0x26 || b == 0x3C || isASCIIWhitespace(b) {
                    break
                }
                utf8.formIndex(after: &scan)
                steps += 1
            }
            guard let semi = semiIdx, semi > entityStart else {
                utf8.formIndex(after: &cursor)
                continue
            }

            var decoded: String? = nil
            if utf8[entityStart] == 0x23 { // `#`
                let numStart = utf8.index(after: entityStart)
                if numStart < semi {
                    let first = utf8[numStart]
                    let isHex = (first == 0x78 || first == 0x58)
                    let digitsStart = isHex ? utf8.index(after: numStart) : numStart
                    if digitsStart < semi {
                        var value: UInt32 = 0
                        var valid = true
                        var dIdx = digitsStart
                        while dIdx < semi {
                            let b = utf8[dIdx]
                            let digit: UInt32
                            if b >= 0x30 && b <= 0x39 {
                                digit = UInt32(b - 0x30)
                            } else if isHex && b >= 0x61 && b <= 0x66 {
                                digit = UInt32(b - 0x61 + 10)
                            } else if isHex && b >= 0x41 && b <= 0x46 {
                                digit = UInt32(b - 0x41 + 10)
                            } else {
                                valid = false
                                break
                            }
                            let radix: UInt32 = isHex ? 16 : 10
                            if value > 0x10_FFFF { valid = false; break }
                            value = value &* radix &+ digit
                            utf8.formIndex(after: &dIdx)
                        }
                        if valid, let scalar = UnicodeScalar(value) {
                            decoded = String(scalar)
                        }
                    }
                }
            } else {
                let first = utf8[entityStart]
                let isAlphaStart = (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A)
                if isAlphaStart && steps >= 2 {
                    let entityName = String(input[entityStart..<semi])
                    decoded = namedHTMLEntities[entityName]
                }
            }

            if let decoded {
                if !didReplace {
                    result.reserveCapacity(input.utf8.count)
                    didReplace = true
                }
                if cursor > copiedUpTo {
                    result += input[copiedUpTo..<cursor]
                }
                result += decoded
                let afterSemi = utf8.index(after: semi)
                copiedUpTo = afterSemi
                cursor = afterSemi
            } else {
                utf8.formIndex(after: &cursor)
            }
        }

        guard didReplace else { return input }
        if copiedUpTo < end {
            result += input[copiedUpTo..<end]
        }
        return result
    }
    private static let namedHTMLEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "shy": "\u{00AD}",
        "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}",
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "laquo": "«", "raquo": "»",
        "mdash": "—", "ndash": "–", "hellip": "…", "middot": "·", "bull": "•",
        "copy": "©", "reg": "®", "trade": "™", "deg": "°", "plusmn": "±", "times": "×", "divide": "÷",
        "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "sect": "§", "para": "¶",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "theta": "θ", "lambda": "λ",
        "mu": "μ", "pi": "π", "sigma": "σ", "phi": "φ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Sigma": "Σ",
        "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "infin": "∞", "sum": "∑", "int": "∫",
        "rarr": "→", "larr": "←", "uarr": "↑", "darr": "↓", "harr": "↔", "rArr": "⇒", "hArr": "⇔",
        "aacute": "á", "eacute": "é", "iacute": "í", "oacute": "ó", "uacute": "ú", "ntilde": "ñ",
        "auml": "ä", "euml": "ë", "iuml": "ï", "ouml": "ö", "uuml": "ü", "szlig": "ß"
    ]

}

// MARK: - Internal XML Delegates

private final class ContainerXMLDelegate: NSObject, XMLParserDelegate {
    var rootFilePath: String?
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "rootfile", rootFilePath == nil {
            rootFilePath = attributeDict["full-path"]
        }
    }
}

private final class OPFXMLDelegate: NSObject, XMLParserDelegate {
    struct ManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: String
    }

    var title: String = ""
    var creator: String = ""
    var language: String = "zh-CN"
    var coverItemID: String?
    var tocItemID: String?
    var manifest: [String: ManifestItem] = [:]
    var spineIDRefs: [String] = []

    private var activeElement: String = ""
    private var textBuffer: String = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        activeElement = local
        textBuffer = ""

        if local == "meta" {
            if attributeDict["name"]?.lowercased() == "cover", let content = attributeDict["content"] {
                coverItemID = content
            }
        } else if local == "item" {
            if let id = attributeDict["id"], let href = attributeDict["href"] {
                manifest[id] = ManifestItem(
                    id: id,
                    href: href,
                    mediaType: attributeDict["media-type"] ?? "",
                    properties: attributeDict["properties"] ?? ""
                )
            }
        } else if local == "spine" {
            if let toc = attributeDict["toc"] {
                tocItemID = toc
            }
        } else if local == "itemref" {
            if let idref = attributeDict["idref"] {
                spineIDRefs.append(idref)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        textBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if local == "title" && title.isEmpty && !trimmed.isEmpty {
            title = trimmed
        } else if local == "creator" && creator.isEmpty && !trimmed.isEmpty {
            creator = trimmed
        } else if local == "language" && !trimmed.isEmpty {
            language = trimmed
        }
        activeElement = ""
        textBuffer = ""
    }
}

private final class NCXXMLDelegate: NSObject, XMLParserDelegate {
    private final class MutableNavNode {
        var title: String = ""
        var src: String = ""
        var level: Int
        var children: [MutableNavNode] = []
        init(level: Int) { self.level = level }
    }

    private let ncxPath: String
    private let pathToSectionIndex: [String: Int]
    private var stack: [MutableNavNode] = []
    private var topNodes: [MutableNavNode] = []
    private var inNavLabelText = false
    private var textBuffer = ""

    init(ncxPath: String, pathToSectionIndex: [String: Int]) {
        self.ncxPath = ncxPath
        self.pathToSectionIndex = pathToSectionIndex
    }

    var rootItems: [TOCItem] {
        func convert(_ node: MutableNavNode) -> TOCItem {
            let resolved = EPUBArchiveReader.resolveRelativePath(node.src, relativeTo: ncxPath)
            let idx = pathToSectionIndex[resolved] ?? pathToSectionIndex[resolved.lowercased()] ?? -1
            return TOCItem(
                title: node.title.isEmpty ? "章节" : node.title,
                pageIndex: idx,
                level: node.level,
                children: node.children.map(convert)
            )
        }
        return topNodes.map(convert)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "navpoint" {
            let node = MutableNavNode(level: stack.count)
            stack.append(node)
        } else if local == "text" && !stack.isEmpty {
            inNavLabelText = true
            textBuffer = ""
        } else if local == "content", let src = attributeDict["src"], let top = stack.last, top.src.isEmpty {
            top.src = src
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        if inNavLabelText {
            textBuffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "text" && inNavLabelText {
            inNavLabelText = false
            let t = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if let top = stack.last, top.title.isEmpty, !t.isEmpty {
                top.title = t
            }
        } else if local == "navpoint", let finished = stack.popLast() {
            if let parent = stack.last {
                parent.children.append(finished)
            } else {
                topNodes.append(finished)
            }
        }
    }
}
