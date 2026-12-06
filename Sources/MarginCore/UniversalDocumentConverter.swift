import Foundation
import AppKit
import PDFKit
import CoreGraphics
import ImageIO
import Darwin

public struct UniversalDocumentConversion: Sendable {
    public let renderedFileURL: URL
    public let originalFileURL: URL
    public let warnings: [String]
    public let pageCount: Int
}

public enum UniversalDocumentConversionError: LocalizedError, Sendable {
    case unsupported(String)
    case invalidArchive
    case missingContent(String)
    case emptyDocument
    case cannotCreatePDF
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .unsupported(let detail): return "本机离线转换暂不支持此文档：\(detail)"
        case .invalidArchive: return "文档容器已损坏或不是可识别的 ZIP 文档"
        case .missingContent(let path): return "文档缺少可读取内容：\(path)"
        case .emptyDocument: return "文档没有可读取的正文或图像"
        case .cannotCreatePDF: return "无法构建本地可检索阅读缓存"
        case .tooLarge: return "文档超过本地单次排版限制，请拆分后导入"
        }
    }
}

/// Pure local import conversion. No web view, network load, AppleScript,
/// office application launch or QuickLook window is involved. Legacy/iWork
/// fallback uses the system preview generator with its mandatory no-display -o.
/// The normalized PDF is explicitly a reading representation; fidelity warnings
/// remain attached to the imported document instead of promising lossless Office.
public enum UniversalDocumentConverter {
    public static func convert(
        at fileURL: URL,
        documentID: String = UUID().uuidString,
        mediaDirectory: URL
    ) throws -> UniversalDocumentConversion {
        try Task.checkCancellation()
        let fm = FileManager.default
        let root = mediaDirectory.appendingPathComponent("documents", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(documentID, isDirectory: true)
        let staging = root.appendingPathComponent(".\(documentID)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        var installed = false
        defer { if !installed { try? fm.removeItem(at: staging) } }
        let ext = fileURL.pathExtension.lowercased()
        let original = staging.appendingPathComponent("original.\(ext)")
        try fm.copyItem(at: fileURL, to: original)
        let output = staging.appendingPathComponent("reader.pdf")
        var warnings: [String] = []

        if ext == "pdf" {
            guard let pdf = PDFDocument(url: original), !pdf.isLocked, pdf.pageCount > 0 else {
                throw UniversalDocumentConversionError.emptyDocument
            }
            try fm.copyItem(at: original, to: output)
        } else if DocumentFormat.detect(from: fileURL) == .image {
            try imagePDF(at: original, output: output)
            warnings = ["图像保留原始像素；扫描文字可通过阅读器的 Vision OCR 摘录。动图按静态帧阅读。"]
        } else {
            let sections: [NSAttributedString]
            switch ext {
            case "rtf", "rtfd", "doc", "docx":
                let type: NSAttributedString.DocumentType
                switch ext {
                case "rtf": type = .rtf
                case "rtfd": type = .rtfd
                case "doc": type = .docFormat
                default: type = .officeOpenXML
                }
                do {
                    let rich = try NSAttributedString(url: original,
                        options: [.documentType: type.rawValue], documentAttributes: nil)
                    guard rich.length > 0 else { throw UniversalDocumentConversionError.emptyDocument }
                    sections = [normalize(rich)]
                } catch {
                    guard ext == "docx" else { throw error }
                    sections = [try readWordXML(original)]
                    warnings.append("此 DOCX 使用正文重排；浮动对象、复杂表格和原始分页可能不同。")
                }
                warnings.append("已保留原文件；本地阅读版重新分页，复杂页眉、修订或专有排版可能不同。")
            case "html", "htm":
                sections = [try offlineHTML(try Data(contentsOf: original), baseURL: fileURL.deletingLastPathComponent())]
                warnings.append("离线网页阅读版保留正文、标题、基本样式与本地图片；脚本、远程资源和复杂 CSS 不执行。")
            case "webarchive":
                let raw = try PropertyListSerialization.propertyList(from: Data(contentsOf: original), options: [], format: nil)
                guard let archive = raw as? [String: Any],
                      let main = archive["WebMainResource"] as? [String: Any],
                      let html = main["WebResourceData"] as? Data else {
                    throw UniversalDocumentConversionError.missingContent("WebMainResource")
                }
                var images: [String: Data] = [:]
                for item in archive["WebSubresources"] as? [[String: Any]] ?? [] {
                    if let url = item["WebResourceURL"] as? String, let data = item["WebResourceData"] as? Data {
                        images[url] = data
                    }
                }
                let base = (main["WebResourceURL"] as? String).flatMap(URL.init(string:)) ?? fileURL
                sections = [try offlineHTML(html, baseURL: base, resources: images)]
                warnings.append("WebArchive 使用已归档资源进行纯离线重排；脚本及未归档的远程内容不加载。")
            case "csv":
                sections = [csvAttributedString(try decodeText(at: original))]
                warnings.append("CSV 按原始字段值排版；不推断公式或更改数值。")
            case "pptx":
                sections = try readSlides(original)
                warnings.append("演示文稿以逐页可检索正文和嵌入图片重排；动画、母版与精确对象位置保留在原文件中。")
            case "xlsx":
                sections = try readWorkbook(original)
                warnings.append("工作表保留单元格文字与缓存数值；公式不重算，缺少缓存结果的公式显示表达式或说明。图表与复杂样式保留在原文件中。")
            case "ppt", "xls":
                if let preview = try quickLookReadingRepresentation(original, outputPDF: output) {
                    sections = preview
                    warnings.append("旧版 Office 使用 macOS 本地 QuickLook 预览构建阅读版；公式不重算，预览兼容性取决于本机格式组件。")
                } else {
                    throw UniversalDocumentConversionError.unsupported("\(ext.uppercased()) 的本机预览组件未提供可读 PDF/HTML；请导出 PDF 或新版 Office 格式")
                }
            case "pages", "key", "numbers":
                let archive = try UniversalDocumentArchive(url: original)
                if let preview = archive.paths.first(where: { $0.lowercased().hasSuffix("preview.pdf") }) {
                    let previewData = try archive.contents(preview)
                    guard let pdf = PDFDocument(data: previewData), pdf.pageCount > 0 else {
                        throw UniversalDocumentConversionError.emptyDocument
                    }
                    try previewData.write(to: output, options: .atomic)
                    sections = []
                    warnings.append("阅读版使用文件内嵌的 PDF 预览；预览是否包含最新编辑取决于原文件保存状态。")
                } else if let xml = archive.paths.first(where: { $0 == "index.xml" || $0 == "index.apxl" }) {
                    sections = [styledText(try xmlText(archive.contents(xml)))]
                    warnings.append("iWork 阅读版由内嵌 XML 正文重排；复杂对象和原始布局保留在原文件中。")
                } else if let preview = try quickLookReadingRepresentation(original, outputPDF: output) {
                    sections = preview
                    warnings.append("iWork 阅读版使用 macOS 本地 QuickLook 预览；完整性取决于原文件和本机组件，专有交互对象、动画和公式重算保留在原文件中。")
                } else {
                    throw UniversalDocumentConversionError.unsupported("\(ext.uppercased()) 文件没有可读 PDF/HTML 预览；请在原应用导出 PDF")
                }
            case "md", "markdown", "txt":
                let text = try decodeText(at: original)
                sections = [styledText(text)]
                if ext != "txt" { warnings.append("Markdown 转换保留源码文字；原生 Markdown 阅读器提供完整排版。") }
            default:
                throw UniversalDocumentConversionError.unsupported(ext.uppercased())
            }
            if !sections.isEmpty {
                try writePDF(sections: sections, to: output, landscape: ext == "pptx" || ext == "ppt" || ext == "csv" || ext == "xlsx" || ext == "xls")
            }
        }
        try Task.checkCancellation()
        guard let pdf = PDFDocument(url: output), pdf.pageCount > 0 else {
            throw UniversalDocumentConversionError.cannotCreatePDF
        }
        let count = pdf.pageCount
        let manifest: [String: Any] = [
            "version": 1, "sourceFileName": fileURL.lastPathComponent,
            "sourceExtension": ext, "sourcePath": fileURL.path,
            "renderedFileName": "reader.pdf", "originalFileName": original.lastPathComponent,
            "pageCount": count, "warnings": warnings,
            "createdAt": MarginSharedFormatters.iso8601String(from: Date())
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try manifestData.write(to: staging.appendingPathComponent("conversion.json"), options: .atomic)
        try fm.moveItem(at: staging, to: destination)
        installed = true
        return UniversalDocumentConversion(
            renderedFileURL: destination.appendingPathComponent("reader.pdf"),
            originalFileURL: destination.appendingPathComponent(original.lastPathComponent),
            warnings: warnings, pageCount: count)
    }

    /// The -o argument is mandatory: qlmanage documents that it suppresses
    /// preview display. No file is opened in an application, even on failure.
    /// Returning an empty array means a preview PDF was copied directly;
    /// source completeness cannot be inferred from a preview generator.
    private static func quickLookReadingRepresentation(_ source: URL, outputPDF: URL) throws -> [NSAttributedString]? {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent("aexus_conversion_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporary) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        process.arguments = ["-p", "-o", temporary.path, source.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return nil }
        if ended.wait(timeout: .now() + 20) == .timedOut {
            process.terminate()
            if ended.wait(timeout: .now() + 2) == .timedOut {
                // Only the process created above is eligible for this timeout.
                Darwin.kill(process.processIdentifier, SIGKILL)
                _ = ended.wait(timeout: .now() + 1)
            }
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let enumerator = fm.enumerator(at: temporary, includingPropertiesForKeys: [.isRegularFileKey])
        var files: [URL] = []
        while let child = enumerator?.nextObject() as? URL {
            if (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { files.append(child) }
        }
        if let pdfURL = files.first(where: { $0.pathExtension.lowercased() == "pdf" }),
           let pdf = PDFDocument(url: pdfURL), pdf.pageCount > 0 {
            try fm.copyItem(at: pdfURL, to: outputPDF)
            return []
        }
        let htmlFiles = files.filter { ["html", "htm"].contains($0.pathExtension.lowercased()) }.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        var sections: [NSAttributedString] = []
        for html in htmlFiles {
            if let rich = try? offlineHTML(Data(contentsOf: html), baseURL: html.deletingLastPathComponent()),
               !rich.string.replacingOccurrences(of: "\u{FFFC}", with: "")
                   .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sections.append(rich)
            }
        }
        return sections.isEmpty ? nil : sections
    }

    public static func decodeText(at url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]),
           let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        var used: String.Encoding = .utf8
        return try String(contentsOf: url, usedEncoding: &used)
    }

    private static func styledText(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 5
        paragraph.tabStops = (1...24).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 90) }
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph
        ])
    }

    private static func normalize(_ attributed: NSAttributedString, attachmentSize: CGSize = CGSize(width: 510, height: 680)) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: attributed)
        let all = NSRange(location: 0, length: result.length)
        attributed.enumerateAttribute(.font, in: all) { font, range, _ in
            if font == nil { result.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: range) }
        }
        attributed.enumerateAttribute(.foregroundColor, in: all) { color, range, _ in
            if color == nil { result.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        // Scale unusually large attachments to the printable area before layout.
        attributed.enumerateAttribute(.attachment, in: all) { value, _, _ in
            guard let attachment = value as? NSTextAttachment,
                  let image = attachment.image ?? (attachment.attachmentCell as? NSTextAttachmentCell)?.image,
                  image.size.width > attachmentSize.width || image.size.height > attachmentSize.height else { return }
            let ratio = min(attachmentSize.width / max(1, image.size.width), attachmentSize.height / max(1, image.size.height))
            let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            attachment.image = NSImage(size: size, flipped: false) { rect in
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                return true
            }
        }
        return result
    }

    private static func writePDF(sections: [NSAttributedString], to url: URL, landscape: Bool) throws {
        var paper = landscape ? CGRect(x: 0, y: 0, width: 842, height: 595)
                              : CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &paper, nil) else {
            throw UniversalDocumentConversionError.cannotCreatePDF
        }
        var pdfClosed = false
        defer { if !pdfClosed { context.closePDF() } }
        let inset: CGFloat = 42
        let printable = CGSize(width: paper.width - inset * 2, height: paper.height - inset * 2)
        var totalPages = 0
        var outlineEntries: [(title: String, pageIndex: Int)] = []
        var seenOutlineKeys: Set<String> = []
        for (secIdx, section) in sections.enumerated() {
            try Task.checkCancellation()
            guard section.length > 0 else { continue }
            let sectionStartPage = totalPages
            var sectionRecordedAnyHeading = false
            let storage = NSTextStorage(attributedString: normalize(section, attachmentSize: printable))
            let layout = NSLayoutManager()
            layout.usesFontLeading = true
            storage.addLayoutManager(layout)
            var previousEnd = 0
            while previousEnd < layout.numberOfGlyphs {
                try Task.checkCancellation()
                guard totalPages < 10000 else { throw UniversalDocumentConversionError.tooLarge }
                let container = NSTextContainer(size: printable)
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
                let glyphs = layout.glyphRange(for: container)
                guard glyphs.length > 0, NSMaxRange(glyphs) > previousEnd else {
                    throw UniversalDocumentConversionError.cannotCreatePDF
                }
                // Collect multi-heading bookmarks (e.g., h1-h3 / bold >= 14pt or font >= 15pt) across pages for HTML/DOCX PDF outlines.
                let charRange = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                if charRange.length > 0 {
                    let nsStr = storage.string as NSString
                    storage.enumerateAttribute(.font, in: charRange, options: []) { value, attrRange, _ in
                        guard let font = value as? NSFont else { return }
                        let isBold = NSFontManager.shared.traits(of: font).contains(.boldFontMask)
                        let isHeadingFont = font.pointSize >= 15.0 || (isBold && font.pointSize >= 14.0)
                        guard isHeadingFont else { return }
                        let rawText = nsStr.substring(with: attrRange)
                        for line in rawText.components(separatedBy: .newlines) {
                            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard clean.count >= 2 else { continue }
                            let title = String(clean.prefix(80))
                            let dedupKey = "\(totalPages)|\(title)"
                            if seenOutlineKeys.insert(dedupKey).inserted {
                                outlineEntries.append((title: title, pageIndex: totalPages))
                                sectionRecordedAnyHeading = true
                            }
                        }
                    }
                }
                context.beginPDFPage(nil)
                context.saveGState()
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(paper)
                context.translateBy(x: 0, y: paper.height)
                context.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                layout.drawBackground(forGlyphRange: glyphs, at: CGPoint(x: inset, y: inset))
                layout.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: inset, y: inset))
                NSGraphicsContext.restoreGraphicsState()
                context.restoreGState()
                context.endPDFPage()
                previousEnd = NSMaxRange(glyphs)
                totalPages += 1
            }
            if !sectionRecordedAnyHeading {
                let firstNonEmptyLine = section.string
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                if let heading = firstNonEmptyLine, !heading.isEmpty {
                    let title = String(heading.prefix(80))
                    let dedupKey = "\(sectionStartPage)|\(title)"
                    if seenOutlineKeys.insert(dedupKey).inserted {
                        outlineEntries.append((title: title, pageIndex: sectionStartPage))
                    }
                } else if sections.count > 1 {
                    outlineEntries.append((title: "第 \(secIdx + 1) 节", pageIndex: sectionStartPage))
                }
            }
        }
        guard totalPages > 0 else { throw UniversalDocumentConversionError.emptyDocument }
        context.closePDF()
        pdfClosed = true

        if !outlineEntries.isEmpty, let pdfDoc = PDFDocument(url: url) {
            let root = PDFOutline()
            for entry in outlineEntries where entry.pageIndex >= 0 && entry.pageIndex < pdfDoc.pageCount {
                guard let page = pdfDoc.page(at: entry.pageIndex) else { continue }
                let item = PDFOutline()
                item.label = entry.title
                item.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .mediaBox).height))
                root.insertChild(item, at: root.numberOfChildren)
            }
            if root.numberOfChildren > 0 {
                pdfDoc.outlineRoot = root
                _ = pdfDoc.write(to: url)
            }
        }
    }

    private static func imagePDF(at source: URL, output: URL) throws {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetCount(imageSource) > 0 else {
            throw UniversalDocumentConversionError.emptyDocument
        }
        var paper = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: output as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &paper, nil) else {
            throw UniversalDocumentConversionError.cannotCreatePDF
        }
        defer { context.closePDF() }
        let count = source.pathExtension.lowercased() == "gif" ? 1 : CGImageSourceGetCount(imageSource)
        for index in 0..<count {
            try Task.checkCancellation()
            guard let image = CGImageSourceCreateImageAtIndex(imageSource, index, nil) else { continue }
            let ratio = min(paper.width / CGFloat(image.width), paper.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * ratio, height: CGFloat(image.height) * ratio)
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(paper)
            context.draw(image, in: CGRect(x: (paper.width - size.width) / 2, y: (paper.height - size.height) / 2,
                                          width: size.width, height: size.height))
            context.endPDFPage()
        }
    }

    private static func readWordXML(_ url: URL) throws -> NSAttributedString {
        let archive = try UniversalDocumentArchive(url: url)
        let xml = try XMLDocument(data: archive.contents("word/document.xml"), options: [])
        let paragraphs = try xml.nodes(forXPath: "//*[local-name()='p']")
        let text = try paragraphs.map { node in
            try node.nodes(forXPath: ".//*[local-name()='t' or local-name()='tab' or local-name()='br']").map {
                if $0.localName == "tab" { return "\t" }
                if $0.localName == "br" { return "\n" }
                return $0.stringValue ?? ""
            }.joined()
        }.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw UniversalDocumentConversionError.emptyDocument
        }
        return styledText(text)
    }

    private static func readSlides(_ url: URL) throws -> [NSAttributedString] {
        let archive = try UniversalDocumentArchive(url: url)
        let fallbackPaths = archive.paths.filter {
            $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") && !$0.contains("/_rels/")
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var paths = fallbackPaths
        if let presentationData = try? archive.contents("ppt/presentation.xml"),
           let presentation = try? XMLDocument(data: presentationData, options: []) {
            let relations = try relationshipTargets(archive, path: "ppt/_rels/presentation.xml.rels", base: "ppt")
            let slides = try presentation.nodes(forXPath: "//*[local-name()='sldIdLst']/*[local-name()='sldId']")
            if !slides.isEmpty {
                paths = try slides.map { node in
                    guard let element = node as? XMLElement,
                          let id = relationshipID(element), let path = relations[id] else {
                        throw UniversalDocumentConversionError.missingContent("PowerPoint slide relationship")
                    }
                    return path
                }
            }
        }
        guard !paths.isEmpty else { throw UniversalDocumentConversionError.emptyDocument }
        return try paths.enumerated().map { index, path in
            let xml = try XMLDocument(data: archive.contents(path), options: [])
            let paragraphs = try xml.nodes(forXPath: "//*[local-name()='p']")
            let text = try paragraphs.map { paragraph in
                try paragraph.nodes(forXPath: ".//*[local-name()='t']").compactMap(\.stringValue).joined()
            }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            let content = NSMutableAttributedString(attributedString: styledText("第 \(index + 1) 页\n\n" + text))
            let relsPath = (path as NSString).deletingLastPathComponent + "/_rels/" + (path as NSString).lastPathComponent + ".rels"
            if let relsData = try? archive.contents(relsPath),
               let rels = try? XMLDocument(data: relsData, options: []) {
                for node in (try? rels.nodes(forXPath: "//*[local-name()='Relationship']")) ?? [] {
                    guard let element = node as? XMLElement,
                          let target = element.attribute(forName: "Target")?.stringValue,
                          (element.attribute(forName: "Type")?.stringValue ?? "").hasSuffix("/image") else { continue }
                    let resolved = URL(fileURLWithPath: "/ppt/slides").appendingPathComponent(target).standardizedFileURL.path.dropFirst()
                    if let bytes = try? archive.contents(String(resolved)), let image = NSImage(data: bytes) {
                        content.append(imageAttachment(image, maxWidth: 700, maxHeight: 300))
                    }
                }
            }
            return content
        }
    }

    private static func readWorkbook(_ url: URL) throws -> [NSAttributedString] {
        let archive = try UniversalDocumentArchive(url: url)
        var strings: [String] = []
        if let data = try? archive.contents("xl/sharedStrings.xml") {
            let xml = try XMLDocument(data: data, options: [])
            strings = try xml.nodes(forXPath: "//*[local-name()='si']").map { node in
                try node.nodes(forXPath: ".//*[local-name()='t']").compactMap(\.stringValue).joined()
            }
        }
        var sheets: [(name: String, path: String)] = []
        if let data = try? archive.contents("xl/workbook.xml"), let xml = try? XMLDocument(data: data, options: []) {
            let relations = try relationshipTargets(archive, path: "xl/_rels/workbook.xml.rels", base: "xl")
            for node in try xml.nodes(forXPath: "//*[local-name()='sheet']") {
                guard let element = node as? XMLElement, let id = relationshipID(element),
                      let path = relations[id] else {
                    throw UniversalDocumentConversionError.missingContent("Excel worksheet relationship")
                }
                sheets.append((element.attribute(forName: "name")?.stringValue ?? "工作表", path))
            }
        }
        if sheets.isEmpty {
            sheets = archive.paths.filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .enumerated().map { ("工作表 \($0.offset + 1)", $0.element) }
        }
        guard !sheets.isEmpty else { throw UniversalDocumentConversionError.emptyDocument }
        return try sheets.map { sheet in
            let xml = try XMLDocument(data: archive.contents(sheet.path), options: [])
            let rows = try xml.nodes(forXPath: "//*[local-name()='sheetData']/*[local-name()='row']")
            var lines = [sheet.name, ""]
            for row in rows {
                var cells: [String] = []
                for rawCell in try row.nodes(forXPath: "./*[local-name()='c']") {
                    guard let cell = rawCell as? XMLElement else { continue }
                    let raw = try cell.nodes(forXPath: "./*[local-name()='v']").first?.stringValue ?? ""
                    let formula = try cell.nodes(forXPath: "./*[local-name()='f']").first
                    let type = cell.attribute(forName: "t")?.stringValue ?? ""
                    let value: String
                    if type == "s", let offset = Int(raw), strings.indices.contains(offset) {
                        value = strings[offset]
                    } else if type == "inlineStr" {
                        value = try cell.nodes(forXPath: ".//*[local-name()='t']").compactMap(\.stringValue).joined()
                    } else if type == "b" {
                        value = raw == "1" ? "TRUE" : "FALSE"
                    } else if raw.isEmpty, let formula {
                        let expression = formula.stringValue ?? ""
                        value = expression.isEmpty ? "[公式无缓存值]" : "=" + expression
                    } else {
                        value = raw
                    }
                    let reference = cell.attribute(forName: "r")?.stringValue ?? ""
                    let column = reference.prefix(while: { $0.isLetter }).uppercased().unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
                    if column >= cells.count && column < 256 {
                        cells.append(contentsOf: repeatElement("", count: column - cells.count))
                    }
                    cells.append(value.replacingOccurrences(of: "\n", with: " "))
                }
                lines.append(cells.joined(separator: "\t"))
            }
            return styledText(lines.joined(separator: "\n"))
        }
    }

    private static func relationshipID(_ element: XMLElement) -> String? {
        element.attribute(forName: "r:id")?.stringValue
            ?? element.attributes?.first(where: { $0.localName == "id" && ($0.name?.contains(":") ?? false) })?.stringValue
    }

    private static func relationshipTargets(_ archive: UniversalDocumentArchive, path: String, base: String) throws -> [String: String] {
        let xml = try XMLDocument(data: archive.contents(path), options: [])
        var result: [String: String] = [:]
        for node in try xml.nodes(forXPath: "//*[local-name()='Relationship']") {
            guard let element = node as? XMLElement,
                  let id = element.attribute(forName: "Id")?.stringValue,
                  let target = element.attribute(forName: "Target")?.stringValue,
                  element.attribute(forName: "TargetMode")?.stringValue != "External" else { continue }
            let resolved = target.hasPrefix("/") ? String(target.dropFirst())
                : String(URL(fileURLWithPath: "/" + base).appendingPathComponent(target).standardizedFileURL.path.dropFirst())
            result[id] = resolved
        }
        return result
    }

    private static func xmlText(_ data: Data) throws -> String {
        let xml = try XMLDocument(data: data, options: [])
        return try xml.nodes(forXPath: "//*[local-name()='p' or local-name()='text' or local-name()='string' or local-name()='span'][not(ancestor::*[local-name()='p' or local-name()='text' or local-name()='string' or local-name()='span'])]")
            .compactMap(\.stringValue).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
    }

    private static func csvAttributedString(_ text: String) -> NSAttributedString {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if char == "\"" {
                if quoted && index + 1 < chars.count && chars[index + 1] == "\"" {
                    field.append("\""); index += 1
                } else { quoted.toggle() }
            } else if char == "," && !quoted {
                row.append(field); field = ""
            } else if (char == "\n" || char == "\r" || char == "\r\n") && !quoted {
                row.append(field); rows.append(row); row = []; field = ""
                if char == "\r" && index + 1 < chars.count && chars[index + 1] == "\n" { index += 1 }
            } else { field.append(char) }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return styledText(rows.map { $0.map { $0.replacingOccurrences(of: "\n", with: " ↵ ") }.joined(separator: "\t") }.joined(separator: "\n"))
    }

    private static func imageAttachment(_ image: NSImage, maxWidth: CGFloat = 490, maxHeight: CGFloat = 620) -> NSAttributedString {
        let attachment = NSTextAttachment()
        let scale = min(1, min(maxWidth / max(1, image.size.width), maxHeight / max(1, image.size.height)))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        attachment.image = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        let content = NSMutableAttributedString(string: "\n")
        content.append(NSAttributedString(attachment: attachment))
        content.append(NSAttributedString(string: "\n"))
        return content
    }

    private static func offlineHTML(_ data: Data, baseURL: URL, resources: [String: Data] = [:]) throws -> NSAttributedString {
        let xml = try XMLDocument(data: data, options: [.documentTidyHTML])
        let output = NSMutableAttributedString(string: "")
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black
        ]
        let blocks: Set<String> = ["p", "div", "section", "article", "blockquote", "pre", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6"]
        func visit(_ node: XMLNode, attributes: [NSAttributedString.Key: Any]) {
            if node.kind == .text {
                output.append(NSAttributedString(string: node.stringValue ?? "", attributes: attributes))
                return
            }
            let tag = (node.localName ?? node.name ?? "").lowercased()
            guard !["script", "style", "head", "iframe", "object", "embed", "noscript"].contains(tag) else { return }
            var next = attributes
            if ["b", "strong", "h1", "h2", "h3", "h4", "h5", "h6"].contains(tag) {
                let size: CGFloat = tag == "h1" ? 24 : (tag == "h2" ? 19 : (tag == "h3" ? 16 : 12))
                next[.font] = NSFont.boldSystemFont(ofSize: size)
            } else if tag == "i" || tag == "em" {
                next[.font] = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12), toHaveTrait: .italicFontMask)
            } else if tag == "pre" || tag == "code" {
                next[.font] = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            }
            if tag == "br" { output.append(NSAttributedString(string: "\n", attributes: next)); return }
            if tag == "img", let element = node as? XMLElement,
               let source = element.attribute(forName: "src")?.stringValue {
                let resolved = URL(string: source, relativeTo: baseURL)?.absoluteURL
                var bytes = resources[source] ?? resolved.flatMap { resources[$0.absoluteString] }
                if bytes == nil, source.hasPrefix("data:image"), let comma = source.firstIndex(of: ",") {
                    bytes = Data(base64Encoded: String(source[source.index(after: comma)...]))
                }
                if bytes == nil, let resolved, resolved.isFileURL { bytes = try? Data(contentsOf: resolved) }
                if let bytes, let image = NSImage(data: bytes) { output.append(imageAttachment(image)) }
                else if let alt = element.attribute(forName: "alt")?.stringValue, !alt.isEmpty {
                    output.append(NSAttributedString(string: "[\(alt)]", attributes: next))
                }
                return
            }
            if blocks.contains(tag), output.length > 0, !output.string.hasSuffix("\n") {
                output.append(NSAttributedString(string: "\n", attributes: next))
            }
            if tag == "li" { output.append(NSAttributedString(string: "• ", attributes: next)) }
            for child in node.children ?? [] { visit(child, attributes: next) }
            if tag == "td" || tag == "th" { output.append(NSAttributedString(string: "\t", attributes: next)) }
            if blocks.contains(tag) { output.append(NSAttributedString(string: "\n", attributes: next)) }
        }
        if let root = xml.rootElement() { visit(root, attributes: baseAttributes) }
        guard output.length > 0 else { throw UniversalDocumentConversionError.emptyDocument }
        return normalize(output)
    }
}
