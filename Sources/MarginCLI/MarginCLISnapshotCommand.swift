import Foundation
import Darwin
import AppKit
import MarginCore
import MarginUI

// MARK: - `aexus-margin ui-snapshot` Offscreen 2x Retina Renderer & Geometry Validator CLI

public enum MarginCLISnapshotCommand {

    public struct SnapshotBatchOutput: Codable, Sendable {
        public let count: Int
        public let outputDirectory: String
        public let snapshots: [HeadlessSnapshotItemReport]
    }

    public static func run(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        mediaDir: URL,
        fmt: MarginCLIFormatter
    ) throws {
        try run(
            cmd: cmd,
            sourceDatabasePath: db.databasePath,
            mediaDir: mediaDir,
            fmt: fmt
        )
    }

    public static func run(
        cmd: MarginCLIParsedCommand,
        sourceDatabasePath: String,
        mediaDir: URL,
        fmt: MarginCLIFormatter
    ) throws {
        // Parse --scene (supports single scene, comma-separated scenes, or 'all')
        let primary = cmd.positional(0)?.lowercased() ?? "ui-snapshot"
        let posSceneIdx = (primary == "ui" || primary == "gui") ? 2 : 1
        if cmd.hasFlag("list-scenes", "scene-catalog") || cmd.positional(posSceneIdx) == "list-scenes" {
            let catalog = HeadlessSnapshotCatalog.entries.filter {
                !cmd.hasFlag("supported-only") || $0.availability == "renderable"
            }
            try fmt.emitList(
                catalog,
                quietIds: catalog.map(\.scene),
                headers: ["SCENE", "CATEGORY", "KIND", "STATUS", "SOURCE"],
                rows: catalog.map { [$0.scene, $0.category, $0.kind, $0.availability, $0.productionSource] },
                footer: "Renderable scenes use production views. Unsupported native surfaces are listed explicitly and excluded from --scene all. Use --all-themes --scale 2 for Retina theme coverage."
            )
            return
        }
        let rawSceneSpec = cmd.hasFlag("all-scenes", "all")
            ? "all"
            : (cmd.flag("scene", "scenes", "page", "view")
                ?? cmd.positional(posSceneIdx)
                ?? "library-docs")

        let targetScenes: [HeadlessSnapshotScene] = try parseScenes(spec: rawSceneSpec)

        // Parse --theme (supports single theme, comma-separated themes, or 'all' / --all-themes)
        let rawThemeSpec = cmd.hasFlag("all-themes")
            ? "all"
            : (cmd.flag("theme", "themes") ?? "lightWhite")
        let targetThemes: [ThemePreset] = try parseThemes(spec: rawThemeSpec)

        // Parse --size WxH (default 1320x840) and --scale (default 2.0)
        let size: CGSize = try {
            guard let rawSize = cmd.flag("size", "resolution") else {
                let w = cmd.doubleFlag("width", default: 1320) ?? 1320
                let h = cmd.doubleFlag("height", default: 840) ?? 840
                guard w.isFinite, h.isFinite else {
                    throw MarginCLIError.invalidInput("Snapshot width and height must be finite numbers.")
                }
                return CGSize(width: max(640, w), height: max(480, h))
            }
            let parts = rawSize.lowercased().split(separator: "x").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, parts.allSatisfy(\.isFinite), parts[0] >= 320, parts[1] >= 240 else {
                throw MarginCLIError.invalidInput("Invalid --size '\(rawSize)'. Expected WxH (e.g. 1320x840).")
            }
            return CGSize(width: parts[0], height: parts[1])
        }()
        let requestedScale = cmd.doubleFlag("scale") ?? 2.0
        guard requestedScale.isFinite else {
            throw MarginCLIError.invalidInput("Snapshot scale must be a finite number.")
        }
        let scale = CGFloat(max(1.0, min(3.0, requestedScale)))

        let isMulti = targetScenes.count > 1 || targetThemes.count > 1
        let rawOut = cmd.flag("out", "output", "out-dir", "output-dir", "o") ?? "/tmp/aexus_margin_snapshots"
        let expandedOut = MarginCLIPaths.expand(rawOut)
        let explicitBoundsOut = cmd.flag("bounds-out", "geometry-out", "bounds").map(MarginCLIPaths.expand)

        let isDemo = cmd.hasFlag("demo", "seed-demo")

        // Always isolate snapshot execution inside a temporary directory under NSTemporaryDirectory()
        // so live `margin.sqlite` bytes, mtime, `app_kv(theme_preset)`, and `study_sets.updated_at` stay 100% untouched.
        let fm = FileManager.default
        let tempEnvDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aexus_ui_snapshot_env_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempEnvDir, withIntermediateDirectories: true)
        let tempDBPath = tempEnvDir.appendingPathComponent(isDemo ? "demo.sqlite" : "live_snapshot.sqlite").path
        let priorMarginDBEnv = getenv("AEXUS_MARGIN_DB").map { String(cString: $0) }
        setenv("AEXUS_MARGIN_DB", tempDBPath, 1)
        defer {
            if let priorMarginDBEnv {
                setenv("AEXUS_MARGIN_DB", priorMarginDBEnv, 1)
            } else {
                unsetenv("AEXUS_MARGIN_DB")
            }
            Darwin.unlink(tempEnvDir.appendingPathComponent("media").path)
            Darwin.unlink(tempEnvDir.appendingPathComponent("Media").path)
            try? fm.removeItem(at: tempEnvDir)
        }

        // Execute strictly on MainActor with prohibited activation policy (zero window, zero focus steal)
        let reports: [HeadlessSnapshotItemReport] = try MainActor.assumeIsolated {
            HeadlessUISnapshotEngine.ensureHeadlessProhibited()

            let targetStore: MarginWorkspaceStore
            if isDemo {
                let demoDB = try MarginDatabase(path: tempDBPath)
                targetStore = MarginWorkspaceStore(database: demoDB)
                HeadlessUISnapshotEngine.seedRichDemoWorkspaceIfEmpty(into: targetStore)
            } else {
                let cloneSQLiteURL = URL(fileURLWithPath: tempDBPath)
                if fm.fileExists(atPath: sourceDatabasePath) {
                    try fm.copyItem(atPath: sourceDatabasePath, toPath: cloneSQLiteURL.path)
                    for suffix in ["-wal", "-shm"] {
                        let sidecarSrc = sourceDatabasePath + suffix
                        if fm.fileExists(atPath: sidecarSrc) {
                            try? fm.copyItem(atPath: sidecarSrc, toPath: cloneSQLiteURL.path + suffix)
                        }
                    }
                }
                if fm.fileExists(atPath: mediaDir.path) {
                    let lowerLink = tempEnvDir.appendingPathComponent("media")
                    let upperLink = tempEnvDir.appendingPathComponent("Media")
                    try? fm.createSymbolicLink(at: lowerLink, withDestinationURL: mediaDir)
                    if !fm.fileExists(atPath: upperLink.path) {
                        try? fm.createSymbolicLink(at: upperLink, withDestinationURL: mediaDir)
                    }
                }
                let cloneDB = try MarginDatabase(path: cloneSQLiteURL.path)
                targetStore = MarginWorkspaceStore(database: cloneDB)
            }

            var items: [HeadlessSnapshotItemReport] = []
            for sc in targetScenes {
                for th in targetThemes {
                    let pngURL: URL
                    let boundsURL: URL?
                    if !isMulti && expandedOut.lowercased().hasSuffix(".png") {
                        pngURL = URL(fileURLWithPath: expandedOut)
                        if let b = explicitBoundsOut {
                            boundsURL = URL(fileURLWithPath: b)
                        } else {
                            boundsURL = pngURL.deletingPathExtension().appendingPathExtension("bounds.json")
                        }
                    } else {
                        let outDir = URL(fileURLWithPath: expandedOut, isDirectory: true)
                        pngURL = outDir.appendingPathComponent("\(sc.rawValue)__\(th.rawValue)@\(Int(scale))x.png")
                        boundsURL = outDir.appendingPathComponent("\(sc.rawValue)__\(th.rawValue).bounds.json")
                    }

                    let rep = try autoreleasepool {
                        try HeadlessUISnapshotEngine.renderSnapshot(
                            scene: sc,
                            theme: th,
                            store: targetStore,
                            size: size,
                            scale: scale,
                            outputPNGURL: pngURL,
                            outputBoundsJSONURL: boundsURL,
                            allowDemoSeedWhenEmpty: isDemo
                        )
                    }
                    items.append(rep)
                }
            }
            return items
        }

        if reports.count == 1, let single = reports.first {
            try fmt.emitObject(
                single,
                quietId: single.imagePath,
                title: "Rendered Offscreen UI Snapshot (\(single.scene) · \(single.theme) · \(single.scaleFactor)x)",
                fields: [
                    ("Scene", single.scene),
                    ("Theme", single.theme),
                    ("Logical Size", "\(single.pointWidth)×\(single.pointHeight) pt"),
                    ("Retina Pixels", "\(single.pixelWidth)×\(single.pixelHeight) px (\(single.scaleFactor)x)"),
                    ("Sample Colors", "sidebar=\(single.sidebarSampleHex) · stage=\(single.stageSampleHex)"),
                    ("UI Elements", "\(single.elementCount) bounding boxes"),
                    ("PNG Path", single.imagePath),
                    ("Bounds JSON", single.boundsJSONPath ?? "—")
                ]
            )
        } else {
            let batch = SnapshotBatchOutput(
                count: reports.count,
                outputDirectory: expandedOut,
                snapshots: reports
            )
            let rows = reports.map { r in
                [
                    r.scene,
                    r.theme,
                    "\(r.pixelWidth)x\(r.pixelHeight)",
                    r.sidebarSampleHex,
                    r.stageSampleHex,
                    "\(r.elementCount)",
                    r.imagePath
                ]
            }
            if cmd.globals.format == .json || cmd.globals.format == .jsonl || cmd.globals.format == .yaml {
                try fmt.emitObject(
                    batch,
                    quietId: expandedOut,
                    title: "Rendered \(reports.count) Offscreen UI Snapshots",
                    fields: [("Count", "\(reports.count)"), ("Directory", expandedOut)]
                )
            } else {
                try fmt.emitList(
                    reports,
                    quietIds: reports.map(\.imagePath),
                    headers: ["SCENE", "THEME", "PIXELS", "SIDEBAR", "STAGE", "BOXES", "PNG PATH"],
                    rows: rows,
                    footer: "Rendered \(reports.count) offscreen Retina snapshot(s) cleanly (zero window flash)."
                )
            }
        }

        let invalidReports = reports.filter { !$0.issues.isEmpty }
        if !invalidReports.isEmpty {
            let issueCount = invalidReports.reduce(0) { $0 + $1.issues.count }
            let summary = invalidReports.prefix(6).map {
                "\($0.scene)/\($0.theme): \($0.issues.joined(separator: ", "))"
            }.joined(separator: "; ")
            throw MarginCLIError.executionFailed(
                "Snapshot validation failed for \(invalidReports.count)/\(reports.count) capture(s), \(issueCount) issue(s). Full reports were emitted and bounds.json files retained. \(summary)"
            )
        }
    }

    private static func parseScenes(spec: String) throws -> [HeadlessSnapshotScene] {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "all" {
            return HeadlessSnapshotScene.allCases
        }
        if trimmed == "panels" || trimmed == "popovers" || trimmed == "dialogs" {
            return HeadlessSnapshotScene.allCases.filter {
                HeadlessSnapshotCatalog.metadata(for: $0).kind != "window"
            }
        }
        if trimmed == "windows" {
            return HeadlessSnapshotScene.allCases.filter {
                HeadlessSnapshotCatalog.metadata(for: $0).kind == "window"
            }
        }
        let tokens = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !tokens.isEmpty else {
            throw MarginCLIError.invalidInput("Snapshot scene list is empty. Use --list-scenes to inspect the catalog.")
        }
        var out: [HeadlessSnapshotScene] = []
        for tok in tokens {
            if let unavailable = HeadlessSnapshotCatalog.unsupportedNativeSurfaces.first(where: { $0.scene == tok }) {
                throw MarginCLIError.invalidInput("Snapshot scene '\(tok)' is unsupported: \(unavailable.limitations.joined(separator: " "))")
            }
            let normalized: String = {
                switch tok {
                case "library", "main", "home", "launch", "docs": return "library-docs"
                case "list", "docs-list": return "library-docs-list"
                case "folder", "library-folder": return "library-folder"
                case "studysets", "sets": return "library-studysets"
                case "studysets-list", "sets-list": return "library-studysets-list"
                case "decks", "review-decks": return "library-review"
                case "empty": return "library-empty"
                case "reader", "document", "document-mode", "read": return "document-reader"
                case "review-workspace", "review-mode", "deck": return "review-deck"
                case "study", "split", "workspace": return "study-split"
                case "study-inspector", "split-inspector": return "study-split-inspector"
                case "excerpt-bar", "excerpt": return "study-excerpt-bar"
                case "reader-pen-palette", "reader-color-panel": return "reader-pen-expanded-panel"
                case "pen-box", "penbox", "toolbox": return "study-pen-box"
                case "mindmap", "canvas", "cards": return "mindmap-detail"
                case "outline-view": return "outline"
                case "editor", "inspector": return "card-editor"
                case "review", "flashcard", "flip": return "review-card"
                case "review-front", "front": return "review-front"
                case "drawer", "toc", "study-drawer": return "study-drawer"
                default: return tok
                }
            }()
            guard let parsed = HeadlessSnapshotScene(rawValue: normalized) else {
                let valid = HeadlessSnapshotScene.allCases.map(\.rawValue).joined(separator: " | ")
                throw MarginCLIError.invalidInput("Unknown snapshot scene '\(tok)'. Valid: \(valid) | all")
            }
            if !out.contains(parsed) { out.append(parsed) }
        }
        return out
    }

    private static func parseThemes(spec: String) throws -> [ThemePreset] {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "all" {
            return ThemePreset.allCases
        }
        let tokens = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [ThemePreset] = []
        for tok in tokens {
            let lower = tok.lowercased()
            let preset: ThemePreset? = {
                switch lower {
                case "light", "lightwhite", "white", "浅色", "浅色白": return .lightWhite
                case "dark", "darkblack", "black", "暗黑", "深色黑": return .darkBlack
                case "gray", "softgray", "grey", "灰色", "柔和灰": return .softGray
                case "sepia", "warmparchment", "parchment", "棕褐色", "暖黄羊皮纸": return .warmParchment
                case "green", "eyecaregreen", "eyecare", "绿色", "护眼绿": return .eyeCareGreen
                default: return ThemePreset(rawValue: tok)
                }
            }()
            guard let resolved = preset else {
                throw MarginCLIError.invalidInput("Unknown theme '\(tok)'. Valid: lightWhite | darkBlack | softGray | warmParchment | eyeCareGreen | all")
            }
            out.append(resolved)
        }
        return out
    }
}
