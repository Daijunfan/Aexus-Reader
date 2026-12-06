import Foundation
import CoreGraphics
import CoreText
import MarginCore
import ReviewEngine

// MARK: - 500-Page Vector PDF Generator for Stress & 120Hz Benchmarks

public enum MarginCLIStressGenerator {
    public static func generateAcademicPDF(pageCount: Int, outputURL: URL) throws {
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: outputURL as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw MarginCLIError.executionFailed("Unable to create PDF graphics context at \(outputURL.path)")
        }

        let titleFont = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 20, nil)
        let bodyFont = CTFontCreateWithName("PingFangSC-Regular" as CFString, 11.5, nil)
        let monoFont = CTFontCreateWithName("Menlo-Regular" as CFString, 11, nil)

        for p in 0..<max(1, pageCount) {
            ctx.beginPDFPage(nil)
            let chapter = (p / 25) + 1
            let header = "Chapter \(chapter) · Section \((p % 25) + 1) — High-Frequency Knowledge Graph & Spaced Repetition (P.\(p + 1)/\(pageCount))"
            drawLine(header, font: titleFont, x: 48, y: 726, color: CGColor(red: 0.10, green: 0.12, blue: 0.18, alpha: 1.0), in: ctx)

            let bodyLines = [
                "定理 \(chapter).\((p % 25) + 1)：在局部空间索引 R-Tree 与异步瓦片缓存协同下，视口裁剪复杂度降至 O(log N + K)。",
                "Theorem \(chapter).\((p % 25) + 1): Given desired retention R_d = 0.90, FSRS v5 power-law forgetting curve R(t, S) = (1 + 19/81 * t/S)^(-0.5).",
                "Cross-modal alignment binds normalized PDF rect coordinates (x, y, w, h) bidirectionally with MindMap nodes and Anki Cloze cards.",
                "精读批注验证：支持 16 色高亮、离线 Vision OCR (zh-Hans / en-US)、大括号框架布局与 120Hz ProMotion 无闪烁渲染。"
            ]
            for (idx, line) in bodyLines.enumerated() {
                drawLine(line, font: bodyFont, x: 48, y: CGFloat(676 - idx * 36), color: CGColor(red: 0.18, green: 0.20, blue: 0.24, alpha: 1.0), in: ctx)
            }

            let formula = "Formula [\(p + 1)]:  S'_r(D, S, R, G) = S * (1 + exp(w_8) * (11 - D) * S^(-w_9) * (exp(w_10 * (1 - R)) - 1))"
            ctx.setFillColor(CGColor(red: 0.95, green: 0.96, blue: 0.99, alpha: 1.0))
            ctx.fill(CGRect(x: 48, y: 488, width: 516, height: 42))
            drawLine(formula, font: monoFont, x: 58, y: 504, color: CGColor(red: 0.14, green: 0.32, blue: 0.78, alpha: 1.0), in: ctx)

            ctx.setStrokeColor(CGColor(red: 0.22, green: 0.45, blue: 0.85, alpha: 0.75))
            ctx.setLineWidth(1.4)
            ctx.stroke(CGRect(x: 48, y: 320, width: 516, height: 136))
            for k in 0..<5 {
                let bx = CGFloat(68 + k * 98)
                ctx.setFillColor(CGColor(red: 0.20 + Double(k) * 0.12, green: 0.48, blue: 0.82, alpha: 0.18))
                ctx.fill(CGRect(x: bx, y: 356, width: 76, height: 64))
                drawLine("Node \(p * 4 + k + 1)", font: monoFont, x: bx + 8, y: 384, color: CGColor(red: 0.12, green: 0.16, blue: 0.22, alpha: 1.0), in: ctx)
            }

            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private static func drawLine(_ text: String, font: CTFont, x: CGFloat, y: CGFloat, color: CGColor, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

// MARK: - Package Integrity Verifier (`export verify`)

public struct MarginCLIPackageVerificationReport: Codable, Sendable {
    public let ok: Bool
    public let packageType: String
    public let path: String
    public let sizeBytes: Int64
    public let studySetTitle: String?
    public let deckName: String?
    public let nodeCount: Int
    public let excerptCount: Int
    public let cardCount: Int
    public let clozeCardCount: Int
    public let mediaFileCount: Int
    public let revlogCount: Int
}

public enum MarginCLIExportVerifier {
    public static func verifyArchive(at url: URL) throws -> MarginCLIPackageVerificationReport {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MarginCLIError.notFound("Package file not found at '\(url.path)'.")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let ext = url.pathExtension.lowercased()

        if ext == "opkg" {
            let opkgManifest = try ExportCoordinator.verifyOPKG(at: url)
            let ankiSummary = try AnkiApkgExporter.verifyPackage(at: url)
            return MarginCLIPackageVerificationReport(
                ok: true,
                packageType: "opkg",
                path: url.path,
                sizeBytes: size,
                studySetTitle: opkgManifest.studySetTitle,
                deckName: opkgManifest.deckName,
                nodeCount: opkgManifest.nodeCount,
                excerptCount: opkgManifest.excerptCount,
                cardCount: opkgManifest.flashcardCount > 0 ? opkgManifest.flashcardCount : ankiSummary.cardCount,
                clozeCardCount: ankiSummary.clozeCardCount,
                mediaFileCount: opkgManifest.mediaFileCount,
                revlogCount: ankiSummary.revlogCount
            )
        } else if ext == "apkg" {
            let ankiSummary = try AnkiApkgExporter.verifyPackage(at: url)
            return MarginCLIPackageVerificationReport(
                ok: true,
                packageType: "apkg",
                path: url.path,
                sizeBytes: size,
                studySetTitle: nil,
                deckName: ankiSummary.deckName,
                nodeCount: ankiSummary.noteCount,
                excerptCount: 0,
                cardCount: ankiSummary.cardCount,
                clozeCardCount: ankiSummary.clozeCardCount,
                mediaFileCount: ankiSummary.mediaFileCount,
                revlogCount: ankiSummary.revlogCount
            )
        } else {
            let raw = try Data(contentsOf: url)
            let map = try MarginZipArchive.unarchive(data: raw)
            if map["opkg-manifest.json"] != nil {
                let opkgManifest = try ExportCoordinator.verifyOPKG(at: url)
                let ankiSummary = try AnkiApkgExporter.verifyPackage(at: url)
                return MarginCLIPackageVerificationReport(
                    ok: true,
                    packageType: "opkg",
                    path: url.path,
                    sizeBytes: size,
                    studySetTitle: opkgManifest.studySetTitle,
                    deckName: opkgManifest.deckName,
                    nodeCount: opkgManifest.nodeCount,
                    excerptCount: opkgManifest.excerptCount,
                    cardCount: opkgManifest.flashcardCount > 0 ? opkgManifest.flashcardCount : ankiSummary.cardCount,
                    clozeCardCount: ankiSummary.clozeCardCount,
                    mediaFileCount: opkgManifest.mediaFileCount,
                    revlogCount: ankiSummary.revlogCount
                )
            } else if let manifestData = map["manifest.json"],
                      map["studyset.json"] != nil {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let manifest = try decoder.decode(MarginPackageManifest.self, from: manifestData)
                return MarginCLIPackageVerificationReport(
                    ok: true,
                    packageType: "marginpkg",
                    path: url.path,
                    sizeBytes: size,
                    studySetTitle: manifest.studySetTitle,
                    deckName: nil,
                    nodeCount: manifest.nodeCount,
                    excerptCount: manifest.excerptCount,
                    cardCount: manifest.flashcardCount,
                    clozeCardCount: 0,
                    mediaFileCount: manifest.mediaFiles.count,
                    revlogCount: manifest.reviewLogCount
                )
            } else if map["collection.anki2"] != nil || map["collection.anki21"] != nil {
                let ankiSummary = try AnkiApkgExporter.verifyPackage(at: url)
                return MarginCLIPackageVerificationReport(
                    ok: true,
                    packageType: "apkg",
                    path: url.path,
                    sizeBytes: size,
                    studySetTitle: nil,
                    deckName: ankiSummary.deckName,
                    nodeCount: ankiSummary.noteCount,
                    excerptCount: 0,
                    cardCount: ankiSummary.cardCount,
                    clozeCardCount: ankiSummary.clozeCardCount,
                    mediaFileCount: ankiSummary.mediaFileCount,
                    revlogCount: ankiSummary.revlogCount
                )
            }
            throw MarginCLIError.invalidInput("Unrecognized package archive format at '\(url.path)'.")
        }
    }
}
