import Foundation

/// Scalar values retain their JSON types in CLI output and use the existing string KV store.
public enum MarginPreferenceValue: Codable, Equatable, Sendable {
    case string(String)
    case boolean(Bool)
    case integer(Int)
    case number(Double)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? container.decode(Int.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self), value.isFinite { self = .number(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .boolean(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        }
    }

    public var storageValue: String {
        switch self {
        case .string(let value): return value
        case .boolean(let value): return value ? "true" : "false"
        case .integer(let value): return String(value)
        case .number(let value): return String(value)
        }
    }
}

public enum MarginPreferenceError: Error, LocalizedError, Sendable {
    case unknownKey(String)
    case invalidValue(String)
    case persistenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unknownKey(let key): return "Unknown preference '\(key)'. Use settings list."
        case .invalidValue(let message): return message
        case .persistenceFailed(let key): return "Could not persist preference '\(key)'."
        }
    }
}

public struct MarginPreferenceDefinition: Sendable {
    public enum Kind: String, Codable, Sendable { case choice, boolean, integer, number, text }

    public let key: String
    public let storageKey: String
    public let category: String
    public let kind: Kind
    public let defaultValue: MarginPreferenceValue
    public let choices: [String]
    public let minimum: Double?
    public let maximum: Double?
    public let legacyStorageKeys: [String]

    public func parse(_ input: String) throws -> MarginPreferenceValue {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .choice:
            if let value = choices.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
                return .string(value)
            }
        case .boolean:
            switch text.lowercased() {
            case "true", "1", "yes", "on": return .boolean(true)
            case "false", "0", "no", "off": return .boolean(false)
            default: break
            }
        case .integer:
            if let value = Int(text), contains(Double(value)) { return .integer(value) }
        case .number:
            if let value = Double(text), value.isFinite, contains(value) { return .number(value) }
        case .text:
            guard !text.isEmpty else { break }
            if key.hasPrefix("research.browser.template.") {
                guard text.contains("%s"),
                      let url = URL(string: text.replacingOccurrences(of: "%s", with: "query")),
                      let scheme = url.scheme?.lowercased(),
                      ["http", "https"].contains(scheme), url.host?.isEmpty == false else { break }
            }
            return .string(text)
        }
        let expected: String
        if !choices.isEmpty { expected = choices.joined(separator: ", ") }
        else if kind == .boolean { expected = "true or false" }
        else if kind == .text { expected = "http(s) URL template with a host and %s placeholder" }
        else if let minimum, let maximum { expected = "\(kind.rawValue) in \(minimum)...\(maximum)" }
        else { expected = kind.rawValue }
        throw MarginPreferenceError.invalidValue("Invalid value '\(input)' for '\(key)'; expected \(expected).")
    }

    private func contains(_ value: Double) -> Bool {
        (minimum.map { value >= $0 } ?? true) && (maximum.map { value <= $0 } ?? true)
    }
}

public struct MarginPreferenceRecord: Codable, Sendable {
    public let key: String
    public let storageKey: String
    public let category: String
    public let type: MarginPreferenceDefinition.Kind
    public let value: MarginPreferenceValue
    public let defaultValue: MarginPreferenceValue
    public let choices: [String]
    public let minimum: Double?
    public let maximum: Double?
    public let source: String
    public let storedValue: String?
    public let revision: String?
}

/// A scoped legacy bridge result. Records cover submitted keys, not the entire catalog.
public struct MarginLegacyPreferenceSyncResult: Sendable {
    public let records: [MarginPreferenceRecord]
    public let changedKeys: Set<String>
    public let conflictedKeys: Set<String>
}

/// Shared typed CAS outcomes; the legacy bridge keeps its existing source-compatible name.
public typealias MarginPreferenceSyncResult = MarginLegacyPreferenceSyncResult

/// Shared validation and persistence. Runtime document/card state is deliberately not a preference.
public enum MarginPreferenceCatalog {
    public static let definitions: [MarginPreferenceDefinition] = [
        choice("theme", "theme_preset", "theme", ThemePreset.lightWhite.rawValue, ThemePreset.allCases.map(\.rawValue)),
        boolean("history.auto-versions", "history.auto_versions", "history", false),
        choice("reader.extended-note-mode", "reader.extended_note_mode", "reader", "embedded", ["embedded", "margin"]),
        numeric("reader.extended-note-margin-width", "reader.extended_note_margin_width", "reader", 0, 0, 4096),
        choice("reader.display-mode", "reader.display_mode", "reader", ReaderDisplayMode.continuous.rawValue, ReaderDisplayMode.allCases.map(\.rawValue)),
        boolean("reader.two-page-continuous", "reader.two_page_continuous", "reader", false),
        boolean("reader.hand-double-click-note", "reader.hand_double_click_note", "reader", false),
        choice("reader.tool-mode", "reader.tool_mode", "reader", ReaderToolMode.selectText.rawValue, ReaderToolMode.allCases.map(\.rawValue)),
        numeric("reader.zoom", "reader.zoom_scale", "reader", 1.0, 0.25, 5.0),
        boolean("reader.preserve-image-colors", "reader.preserve_image_colors", "reader", true),
        boolean("reader.shows-progress", "reader.shows_progress", "reader", true),
        boolean("reader.library-visible", "reader.library_visible", "reader", false),
        boolean("reader.shows-tabs", "reader.shows_tabs", "reader", true),
        boolean("reader.immersive", "reader.immersive", "reader", false),
        boolean("reader.shows-annotations", "reader.shows_annotations", "reader", true),
        numeric("reader.brightness", "reader.brightness", "reader", 1.0, 0.25, 1.0),
        choice("reader.epub-font", "reader.epub_font", "reader", "system", ["system", "serif", "sans", "rounded", "monospaced"]),
        numeric("reader.epub-font-size", "reader.epub_font_size", "reader", 16.0, 10.0, 40.0),
        numeric("reader.epub-line-spacing", "reader.epub_line_spacing", "reader", 1.5, 1.0, 2.4),
        numeric("reader.epub-paragraph-spacing", "reader.epub_paragraph_spacing", "reader", 0.6, 0.0, 2.0),
        numeric("reader.epub-margin", "reader.epub_margin", "reader", 52.0, 16.0, 100.0),
        boolean("reader.epub-justified", "reader.epub_justified", "reader", true),
        boolean("reader.navigator-visible", "reader.navigator_visible", "reader", true),
        choice("reader.navigator-tab", "reader.navigator_tab", "reader", ReaderDrawerTab.toc.rawValue, ReaderDrawerTab.allCases.map(\.rawValue)),
        boolean("reader.inspector-visible", "reader.inspector_visible", "reader", false),
        choice("study.link-mode", "study.link_mode", "study", StudyLinkMode.both.rawValue, StudyLinkMode.allCases.map(\.rawValue)),
        choice("reader.pen-dock", "mn4.readerPenBoxDockEdge", "reader", "top", ["top", "trailing", "leading", "bottom"]),
        numeric("reader.pen-width", "mn4.readerStrokeLineWidth", "reader", 2.6, 1.0, 12.0),
        numeric("reader.highlighter-width", "mn4.readerHighlighterLineWidth", "reader", 14.0, 8.0, 28.0),
        numeric("reader.stroke-opacity", "mn4.readerStrokeOpacity", "reader", 0.92, 0.25, 1.0),
        integer("excerpt.color", "excerpt.color_index", "excerpt", 0, 0, 15),
        boolean("excerpt.recall-mask", "excerpt.recall_mask_enabled", "excerpt", false),
        choice("excerpt.fill-style", "mn4.readerExcerptFillStyle", "excerpt", "borderAndFill", ["borderAndFill", "fillOnly", "borderOnly"]),
        boolean("excerpt.continuous", "mn4.readerContinuousExcerptMode", "excerpt", false),
        boolean("excerpt.auto-horizontal-expand", "mn4.readerAutoHorizontalExpandRect", "excerpt", false),
        boolean("excerpt.bind-ink-to-card", "mn4.readerBindInkToFocusedCard", "excerpt", false),
        choice("map.tool-mode", "mindmap.tool_mode", "map", MindMapToolMode.select.rawValue, MindMapToolMode.allCases.map(\.rawValue)),
        numeric("map.zoom", "mindmap.zoom_scale", "map", 1.0, 0.15, 4.0),
        boolean("map.show-grid", "com.aexus.marginreader.mindmap.showGrid", "map", false),
        choice("research.browser.provider", "research.browser.provider", "research", "text", ["video", "dictionary", "text", "academic", "questions", "images", "translation", "pdf"]),
        boolean("research.browser.locked", "research.browser.locked", "research", false),
        textual("research.browser.template.video", "research.browser.template.video", "research", "https://search.bilibili.com/all?keyword=%s"),
        textual("research.browser.template.dictionary", "research.browser.template.dictionary", "research", "https://www.youdao.com/result?word=%s&lang=en"),
        textual("research.browser.template.text", "research.browser.template.text", "research", "https://www.bing.com/search?q=%s"),
        textual("research.browser.template.academic", "research.browser.template.academic", "research", "https://scholar.google.com/scholar?q=%s"),
        textual("research.browser.template.questions", "research.browser.template.questions", "research", "https://www.zhihu.com/search?type=content&q=%s"),
        textual("research.browser.template.images", "research.browser.template.images", "research", "https://www.bing.com/images/search?q=%s"),
        textual("research.browser.template.translation", "research.browser.template.translation", "research", "https://translate.google.com/?sl=auto&tl=zh-CN&text=%s&op=translate"),
        textual("research.browser.template.pdf", "research.browser.template.pdf", "research", "https://www.bing.com/search?q=%s%20filetype%3Apdf"),
        choice("review.algorithm", "review_algorithm", "review", ReviewAlgorithm.fsrs.rawValue, ReviewAlgorithm.allCases.map(\.rawValue), legacy: ["review.algorithm"]),
        numeric("review.desired-retention", "review.fsrs.desiredRetention", "review", 0.90, 0.70, 0.97),
        choice("review.speech.speed", "review.speech.speed", "review", "default", ["default", "slow", "fast", "very-fast"]),
        choice("review.speech.language", "review.speech.language", "review", "auto", ["auto", "en-US", "zh-CN", "pt-PT", "fr-FR", "de-DE", "it-IT", "es-ES", "ru-RU", "ja-JP", "ko-KR"])
    ]

    public static var categories: [String] { Array(Set(definitions.map(\.category))).sorted() }

    private static let legacyUserDefaultsKeys: Set<String> = [
        "reader.pen-dock", "reader.pen-width", "reader.highlighter-width", "reader.stroke-opacity",
        "excerpt.fill-style", "excerpt.continuous", "excerpt.auto-horizontal-expand", "excerpt.bind-ink-to-card",
        "map.show-grid"
    ]

    /// Shared contract for legacy UserDefaults migration, mirroring, and reader consumers.
    public static var legacyUserDefaultsDefinitions: [MarginPreferenceDefinition] {
        definitions.filter { legacyUserDefaultsKeys.contains($0.key) }
    }

    public static func definition(for key: String) throws -> MarginPreferenceDefinition {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let definition = definitions.first(where: {
            ([$0.key, $0.storageKey] + $0.legacyStorageKeys).contains { $0.lowercased() == normalized }
        }) else { throw MarginPreferenceError.unknownKey(key) }
        return definition
    }

    public static func list(in database: MarginDatabase, category: String? = nil) throws -> [MarginPreferenceRecord] {
        try database.withReadSnapshot {
            let selected = definitions.filter { category == nil || $0.category == category }
            guard !selected.isEmpty else { return [] }
            let keys = selected.flatMap { [$0.storageKey, revisionKey(for: $0)] + $0.legacyStorageKeys }
            let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ",")
            let query = "SELECT key, value FROM app_kv WHERE key IN (\(placeholders))"
            guard let rows = try? database.queryTextRows(query, keys) else {
                return selected.map { record($0, in: database) }
            }
            var values: [String: String] = [:]
            for row in rows { values[row[0]] = row[1] }
            return selected.map { definition in record(definition, lookup: { values[$0] }) }
        }
    }

    public static func get(_ key: String, in database: MarginDatabase) throws -> MarginPreferenceRecord {
        let definition = try definition(for: key)
        return try database.withReadSnapshot { record(definition, in: database) }
    }

    @discardableResult
    public static func set(_ key: String, value: String, in database: MarginDatabase) throws -> MarginPreferenceRecord {
        let definition = try definition(for: key)
        let parsed = try definition.parse(value)
        // persist returns one record per supplied change, after a successful commit.
        return try persist([(definition, parsed)], in: database)[0]
    }

    /// Validates the entire batch before committing, so compound reader controls are atomic.
    public static func set(_ values: [String: String], in database: MarginDatabase) throws -> [MarginPreferenceRecord] {
        let changes = try values.sorted { $0.key < $1.key }.map { entry in
            let definition = try definition(for: entry.key)
            return (definition, try definition.parse(entry.value))
        }
        return try persist(changes, in: database)
    }

    public static func reset(_ keys: [String], in database: MarginDatabase) throws -> [MarginPreferenceRecord] {
        var seen = Set<String>()
        let selected = try keys.map { try definition(for: $0) }.filter { seen.insert($0.key).inserted }
        guard !selected.isEmpty else {
            throw MarginPreferenceError.invalidValue("Specify a preference or reset --all.")
        }
        return try persist(selected.map { ($0, $0.defaultValue) }, in: database)
    }

    /// Import actual legacy objects only when no database value exists. Existing invalid
    /// values are still explicit database state and must not be overwritten by migration.
    public static func migrateLegacyUserDefaults(
        _ values: [String: MarginPreferenceValue],
        in database: MarginDatabase
    ) throws -> MarginLegacyPreferenceSyncResult {
        try reconcilePreferenceValues(values, expected: nil, allowedDefinitions: legacyUserDefaultsDefinitions, in: database)
    }

    /// Apply captured GUI changes only against the database version that produced their
    /// baseline. Equal normalized values are echoes; newer database records win conflicts.
    public static func persistLegacyUserDefaultsChanges(
        _ values: [String: MarginPreferenceValue],
        expected: [String: MarginPreferenceRecord],
        in database: MarginDatabase
    ) throws -> MarginLegacyPreferenceSyncResult {
        try reconcilePreferenceValues(values, expected: expected, allowedDefinitions: legacyUserDefaultsDefinitions, in: database)
    }

    /// Persist a captured, typed workspace batch against its complete record baseline.
    /// This supplies the same CAS semantics for zoom and other real catalog preferences.
    public static func persistPreferenceChanges(
        _ values: [String: MarginPreferenceValue],
        expected: [String: MarginPreferenceRecord],
        in database: MarginDatabase
    ) throws -> MarginPreferenceSyncResult {
        try reconcilePreferenceValues(values, expected: expected, allowedDefinitions: definitions, in: database)
    }

    private struct LegacyPreferenceCandidate {
        let definition: MarginPreferenceDefinition
        let value: MarginPreferenceValue
        let expected: MarginPreferenceRecord?
    }

    private struct LegacyPreferencePlan {
        let records: [MarginPreferenceRecord]
        let changes: [(MarginPreferenceDefinition, MarginPreferenceValue)]
        let conflicts: Set<String>
    }

    private static func reconcilePreferenceValues(
        _ values: [String: MarginPreferenceValue],
        expected: [String: MarginPreferenceRecord]?,
        allowedDefinitions: [MarginPreferenceDefinition],
        in database: MarginDatabase
    ) throws -> MarginLegacyPreferenceSyncResult {
        let allowed = Dictionary(uniqueKeysWithValues: allowedDefinitions.map { ($0.key, $0) })
        let candidates: [LegacyPreferenceCandidate] = try values.sorted { $0.key < $1.key }.map { entry in
            guard let definition = allowed[entry.key] else {
                throw MarginPreferenceError.unknownKey(entry.key)
            }
            let value = try definition.parse(entry.value.storageValue)
            let baseline: MarginPreferenceRecord?
            if let expected {
                guard let prior = expected[entry.key],
                      prior.key == definition.key, prior.storageKey == definition.storageKey else {
                    throw MarginPreferenceError.invalidValue("Missing or mismatched preference baseline for '\(entry.key)'.")
                }
                baseline = prior
            } else {
                baseline = nil
            }
            return LegacyPreferenceCandidate(definition: definition, value: value, expected: baseline)
        }
        guard !candidates.isEmpty else {
            return MarginLegacyPreferenceSyncResult(records: [], changedKeys: [], conflictedKeys: [])
        }

        // The common no-op path is read-only and emits no notification. A racing writer can
        // still make the final transaction a no-op; callers must suppress normalized echoes.
        let initial = try database.withReadSnapshot { legacyPlan(candidates, in: database) }
        guard !initial.changes.isEmpty else {
            return MarginLegacyPreferenceSyncResult(
                records: initial.records, changedKeys: [], conflictedKeys: initial.conflicts
            )
        }
        return try database.inTransaction {
            let final = legacyPlan(candidates, in: database)
            let saved = try writeValidatedChanges(final.changes, in: database)
            let savedByKey = Dictionary(uniqueKeysWithValues: saved.map { ($0.key, $0) })
            return MarginLegacyPreferenceSyncResult(
                records: final.records.map { savedByKey[$0.key] ?? $0 },
                changedKeys: Set(saved.map(\.key)),
                conflictedKeys: final.conflicts
            )
        }
    }

    private static func legacyPlan(
        _ candidates: [LegacyPreferenceCandidate],
        in database: MarginDatabase
    ) -> LegacyPreferencePlan {
        var records: [MarginPreferenceRecord] = []
        var changes: [(MarginPreferenceDefinition, MarginPreferenceValue)] = []
        var conflicts = Set<String>()
        for candidate in candidates {
            let definition = candidate.definition
            let current = record(definition, in: database)
            records.append(current)
            if let expected = candidate.expected {
                if let raw = current.storedValue,
                   let stored = try? definition.parse(raw), stored == candidate.value {
                    continue
                }
                guard current.storedValue == expected.storedValue,
                      current.revision == expected.revision else {
                    conflicts.insert(definition.key)
                    continue
                }
                changes.append((definition, candidate.value))
            } else if current.storedValue == nil {
                changes.append((definition, candidate.value))
            }
        }
        return LegacyPreferencePlan(records: records, changes: changes, conflicts: conflicts)
    }

    private static func persist(
        _ changes: [(MarginPreferenceDefinition, MarginPreferenceValue)],
        in database: MarginDatabase
    ) throws -> [MarginPreferenceRecord] {
        try database.inTransaction { try writeValidatedChanges(changes, in: database) }
    }

    /// Requires a surrounding write transaction. Read-back detects failures in the legacy
    /// nonthrowing setSetting API; the caller supplies rollback and one commit broadcast.
    private static func writeValidatedChanges(
        _ changes: [(MarginPreferenceDefinition, MarginPreferenceValue)],
        in database: MarginDatabase
    ) throws -> [MarginPreferenceRecord] {
        for (definition, value) in changes {
            for key in [definition.storageKey] + definition.legacyStorageKeys {
                database.setSetting(value.storageValue, forKey: key)
                guard database.getSetting(forKey: key) == value.storageValue else {
                    throw MarginPreferenceError.persistenceFailed(definition.key)
                }
            }
            let key = revisionKey(for: definition)
            let revision = UUID().uuidString
            database.setSetting(revision, forKey: key)
            guard database.getSetting(forKey: key) == revision else {
                throw MarginPreferenceError.persistenceFailed(definition.key)
            }
        }
        return changes.map { record($0.0, in: database) }
    }

    private static func record(_ definition: MarginPreferenceDefinition, in database: MarginDatabase) -> MarginPreferenceRecord {
        record(definition, lookup: database.getSetting(forKey:))
    }

    private static func record(_ definition: MarginPreferenceDefinition, lookup: (String) -> String?) -> MarginPreferenceRecord {
        var raw = lookup(definition.storageKey)
        if raw == nil {
            for key in definition.legacyStorageKeys {
                raw = lookup(key)
                if raw != nil { break }
            }
        }
        var value = definition.defaultValue
        var source = raw == nil ? "default" : "default-invalid"
        if let raw, let parsed = try? definition.parse(raw) {
            value = parsed
            source = "stored"
        } else if definition.key == "review.desired-retention", let raw,
                  let number = Double(raw), number.isFinite,
                  let minimum = definition.minimum, let maximum = definition.maximum {
            // Match the scheduler's established fallback for an older out-of-range value.
            value = .number(min(maximum, max(minimum, number)))
            source = "clamped"
        }
        return MarginPreferenceRecord(
            key: definition.key, storageKey: definition.storageKey, category: definition.category,
            type: definition.kind, value: value, defaultValue: definition.defaultValue,
            choices: definition.choices, minimum: definition.minimum, maximum: definition.maximum,
            source: source, storedValue: raw,
            revision: lookup(revisionKey(for: definition))
        )
    }

    /// Load records through the repository off the main actor, apply here during reload,
    /// and retain the returned snapshot in the store.
    /// Only changed persisted preferences are applied, so unrelated DB notifications do not
    /// reset a reader's transient zoom/tool selection. Unset legacy defaults remain untouched.
    /// Enable legacy mirroring only for the live default store, consistently from its first snapshot.
    /// Database-injected and headless stores never need process-global defaults mutations.
    @MainActor
    @discardableResult
    public static func applyWorkspaceChanges(
        to store: MarginWorkspaceStore,
        records: [MarginPreferenceRecord],
        previous: [String: String],
        mirrorLegacyUserDefaults: Bool = false
    ) -> [String: String] {
        let persisted = records.filter { $0.storedValue != nil }
        var current: [String: String] = [:]
        var researchChanged = false
        for record in persisted {
            // JSON may decode an integral Double as Int; normalize using the catalog type.
            guard let definition = try? Self.definition(for: record.key),
                  let value = try? definition.parse(record.value.storageValue) else { continue }
            let raw = value.storageValue
            let token = record.revision.map { $0 + ":" + raw } ?? raw
            current[definition.key] = token
            guard previous[definition.key] != token else { continue }
            if legacyUserDefaultsKeys.contains(definition.key) {
                if mirrorLegacyUserDefaults {
                    writeLegacyUserDefault(value, forKey: definition.storageKey)
                }
                continue
            }
            if definition.category == "research" {
                researchChanged = true
                continue
            }
            switch (definition.key, value) {
            case ("theme", .string(let raw)):
                if let value = ThemePreset(rawValue: raw), store.theme != value { store.theme = value }
            case ("reader.extended-note-mode", .string(let raw)):
                if let mode = PDFExtendedNote.Mode(rawValue: raw) { store.pdfExtendedDefaultMode = mode }
            case ("reader.extended-note-margin-width", .number(let width)):
                store.pdfExtendedMarginWidth = width
            case ("reader.display-mode", .string(let raw)):
                if let value = ReaderDisplayMode(rawValue: raw) { store.readerDisplayMode = value }
            case ("history.auto-versions", .boolean(let value)): store.autoNotebookVersions = value
            case ("reader.two-page-continuous", .boolean(let value)): store.readerTwoPageContinuous = value
            case ("reader.hand-double-click-note", .boolean(let value)): store.readerHandDoubleClickNote = value
            case ("reader.tool-mode", .string(let raw)):
                if let value = ReaderToolMode(rawValue: raw) { store.readerToolMode = value }
            case ("reader.zoom", .number(let value)): store.readerZoomScale = value
            case ("reader.preserve-image-colors", .boolean(let value)): store.darkModePreserveImageColors = value
            case ("reader.shows-progress", .boolean(let value)): store.readerShowsProgress = value
            case ("reader.library-visible", .boolean(let value)): store.isDocumentLibrarySidebarOpen = value
            case ("reader.shows-tabs", .boolean(let value)): store.readerShowsDocumentTabs = value
            case ("reader.immersive", .boolean(let value)): store.isReaderImmersive = value
            case ("reader.shows-annotations", .boolean(let value)): store.readerShowsAnnotations = value
            case ("reader.brightness", .number(let value)): store.readerBrightness = value
            case ("reader.epub-font", .string(let value)): store.readerEPUBFontFamily = value
            case ("reader.epub-font-size", .number(let value)): store.readerEPUBFontSize = value
            case ("reader.epub-line-spacing", .number(let value)): store.readerEPUBLineSpacing = value
            case ("reader.epub-paragraph-spacing", .number(let value)): store.readerEPUBParagraphSpacing = value
            case ("reader.epub-margin", .number(let value)): store.readerEPUBMargin = value
            case ("reader.epub-justified", .boolean(let value)): store.readerEPUBJustified = value
            case ("reader.navigator-visible", .boolean(let value)): store.isLeftDrawerOpen = value
            case ("reader.navigator-tab", .string(let raw)):
                if let value = ReaderDrawerTab(rawValue: raw) { store.activeDrawerTab = value }
            case ("reader.inspector-visible", .boolean(let value)): store.isResearchDrawerOpen = value
            case ("study.link-mode", .string(let raw)):
                if let value = StudyLinkMode(rawValue: raw) { store.studyLinkMode = value }
            case ("excerpt.color", .integer(let value)): store.activeColorIndex = value
            case ("excerpt.recall-mask", .boolean(let value)): store.recallMaskEnabled = value
            case ("map.tool-mode", .string(let raw)):
                if let value = MindMapToolMode(rawValue: raw) { store.mindMapToolMode = value }
            case ("map.zoom", .number(let value)): store.mindMapZoomScale = value
            case ("review.algorithm", .string(let raw)):
                if let value = ReviewAlgorithm(rawValue: raw), store.reviewAlgorithm != value { store.reviewAlgorithm = value }
            default: break
            }
        }
        if researchChanged { store.didApplyResearchSettings() }
        return current
    }

    @MainActor
    private static func writeLegacyUserDefault(_ value: MarginPreferenceValue, forKey key: String) {
        switch value {
        case .string(let value): UserDefaults.standard.set(value, forKey: key)
        case .boolean(let value): UserDefaults.standard.set(value, forKey: key)
        case .integer(let value): UserDefaults.standard.set(value, forKey: key)
        case .number(let value): UserDefaults.standard.set(value, forKey: key)
        }
    }

    private static func revisionKey(for definition: MarginPreferenceDefinition) -> String {
        "settings.revision.\(definition.key)"
    }

    private static func textual(_ key: String, _ storageKey: String, _ category: String, _ value: String) -> MarginPreferenceDefinition {
        MarginPreferenceDefinition(
            key: key, storageKey: storageKey, category: category, kind: .text,
            defaultValue: .string(value), choices: [], minimum: nil, maximum: nil,
            legacyStorageKeys: []
        )
    }

    private static func choice(
        _ key: String, _ storageKey: String, _ category: String,
        _ defaultValue: String, _ choices: [String], legacy: [String] = []
    ) -> MarginPreferenceDefinition {
        MarginPreferenceDefinition(
            key: key, storageKey: storageKey, category: category, kind: .choice,
            defaultValue: .string(defaultValue), choices: choices,
            minimum: nil, maximum: nil, legacyStorageKeys: legacy
        )
    }

    private static func boolean(_ key: String, _ storageKey: String, _ category: String, _ value: Bool) -> MarginPreferenceDefinition {
        MarginPreferenceDefinition(
            key: key, storageKey: storageKey, category: category, kind: .boolean,
            defaultValue: .boolean(value), choices: [], minimum: nil, maximum: nil, legacyStorageKeys: []
        )
    }

    private static func integer(
        _ key: String, _ storageKey: String, _ category: String, _ value: Int, _ minimum: Int, _ maximum: Int
    ) -> MarginPreferenceDefinition {
        MarginPreferenceDefinition(
            key: key, storageKey: storageKey, category: category, kind: .integer,
            defaultValue: .integer(value), choices: [], minimum: Double(minimum), maximum: Double(maximum), legacyStorageKeys: []
        )
    }

    private static func numeric(
        _ key: String, _ storageKey: String, _ category: String, _ value: Double, _ minimum: Double, _ maximum: Double
    ) -> MarginPreferenceDefinition {
        MarginPreferenceDefinition(
            key: key, storageKey: storageKey, category: category, kind: .number,
            defaultValue: .number(value), choices: [], minimum: minimum, maximum: maximum, legacyStorageKeys: []
        )
    }
}
