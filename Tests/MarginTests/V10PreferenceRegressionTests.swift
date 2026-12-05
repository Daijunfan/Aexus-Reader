import AppKit
import CoreFoundation
import Foundation
import XCTest
@testable import MarginCore
@testable import MarginUI

/// Captures observable transient changes as well as explicit checks inside constructor/clone scopes.
private final class V10LegacyDefaultsProbe: @unchecked Sendable {
    private let defaults: UserDefaults
    private let expected: [String: NSObject]
    private let lock = NSLock()
    private var changedKeys: [String] = []

    init(defaults: UserDefaults, expected: [String: NSObject]) {
        self.defaults = defaults
        self.expected = expected
    }

    func inspect() {
        let changed = expected.compactMap { key, value -> String? in
            guard let current = defaults.object(forKey: key) as? NSObject, current.isEqual(value) else {
                return key
            }
            return nil
        }
        lock.lock()
        changedKeys.append(contentsOf: changed)
        lock.unlock()
    }

    var violations: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(Set(changedKeys)).sorted()
    }
}


/// Exercises persisted preference behavior through the public catalog and production store/clone paths.
@MainActor
final class V10PreferenceRegressionTests: XCTestCase {
    private struct LegacyCase {
        let key: String
        let globalValue: MarginPreferenceValue
        let databaseValue: MarginPreferenceValue
    }

    private let legacyCases: [LegacyCase] = [
        .init(key: "reader.pen-dock", globalValue: .string("leading"), databaseValue: .string("bottom")),
        .init(key: "reader.pen-width", globalValue: .number(1.5), databaseValue: .number(5.5)),
        .init(key: "reader.highlighter-width", globalValue: .number(9.0), databaseValue: .number(21.0)),
        .init(key: "reader.stroke-opacity", globalValue: .number(0.3), databaseValue: .number(0.8)),
        .init(key: "excerpt.fill-style", globalValue: .string("borderOnly"), databaseValue: .string("fillOnly")),
        .init(key: "excerpt.continuous", globalValue: .boolean(false), databaseValue: .boolean(true)),
        .init(key: "excerpt.auto-horizontal-expand", globalValue: .boolean(false), databaseValue: .boolean(true)),
        .init(key: "excerpt.bind-ink-to-card", globalValue: .boolean(false), databaseValue: .boolean(true)),
        .init(key: "map.show-grid", globalValue: .boolean(false), databaseValue: .boolean(true))
    ]

    private func withDatabase(_ body: @MainActor (MarginDatabase) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v10-preferences-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        try body(database)
    }

    private func encodedRecords(in database: MarginDatabase) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(MarginPreferenceCatalog.list(in: database))
    }

    private func defaultsObject(_ value: MarginPreferenceValue) -> NSObject {
        switch value {
        case .string(let value): return value as NSString
        case .boolean(let value): return NSNumber(value: value)
        case .integer(let value): return NSNumber(value: value)
        case .number(let value): return NSNumber(value: value)
        }
    }

    private func withConflictingLegacyDefaults(
        in database: MarginDatabase,
        _ body: @MainActor (V10LegacyDefaultsProbe) throws -> Void
    ) throws {
        let defaults = UserDefaults.standard
        let definitions = try legacyCases.map { try MarginPreferenceCatalog.definition(for: $0.key) }
        // Save the app-domain objects, not registered fallback values, so restoration creates no new preferences.
        let saved: [(String, Any?)] = definitions.map {
            ($0.storageKey, CFPreferencesCopyValue(
                $0.storageKey as CFString,
                kCFPreferencesCurrentApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            ))
        }
        defer {
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }

        var expected: [String: NSObject] = [:]
        for (item, definition) in zip(legacyCases, definitions) {
            try MarginPreferenceCatalog.set(item.key, value: item.databaseValue.storageValue, in: database)
            let object = defaultsObject(item.globalValue)
            defaults.set(object, forKey: definition.storageKey)
            expected[definition.storageKey] = object
        }

        let probe = V10LegacyDefaultsProbe(defaults: defaults, expected: expected)
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in
            probe.inspect()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        probe.inspect()
        try body(probe)
        probe.inspect()
        XCTAssertTrue(probe.violations.isEmpty, "Isolated preferences changed global keys: \(probe.violations)")
    }

    private func withHeadlessApplication(_ body: @MainActor () throws -> Void) rethrows {
        let previous = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previous { setenv("AEXUS_HEADLESS_TEST", previous, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)
        try body()
    }

    func testLegacyReverseSyncRejectsStaleGUIBaselineAfterNewerCLICommit() throws {
        // Cover both a changed value and an explicit same-value CLI write with a newer revision.
        for latestCLIValue in ["8.0", "2.6"] {
            try withDatabase { guiDatabase in
                let key = "reader.pen-width"
                let capturedByGUI = try MarginPreferenceCatalog.set(key, value: "2.6", in: guiDatabase)
                let cliDatabase = try MarginDatabase(path: guiDatabase.databasePath)
                let committedByCLI = try MarginPreferenceCatalog.set(key, value: latestCLIValue, in: cliDatabase)
                XCTAssertNotEqual(capturedByGUI.revision, committedByCLI.revision)

                let staleWrite = try MarginPreferenceCatalog.persistLegacyUserDefaultsChanges(
                    [key: .number(4.0)],
                    expected: [key: capturedByGUI],
                    in: guiDatabase
                )
                XCTAssertTrue(staleWrite.changedKeys.isEmpty)
                XCTAssertEqual(staleWrite.conflictedKeys, [key])
                let conflictRecord = try XCTUnwrap(staleWrite.records.first { $0.key == key })
                XCTAssertEqual(conflictRecord.value, committedByCLI.value)
                XCTAssertEqual(conflictRecord.revision, committedByCLI.revision)
                let persisted = try MarginPreferenceCatalog.get(key, in: guiDatabase)
                XCTAssertEqual(persisted.value, committedByCLI.value)
                XCTAssertEqual(persisted.revision, committedByCLI.revision)

                // A delayed mirror echo of the already-current value is harmless, even with that old baseline.
                let echo = try MarginPreferenceCatalog.persistLegacyUserDefaultsChanges(
                    [key: committedByCLI.value],
                    expected: [key: capturedByGUI],
                    in: guiDatabase
                )
                XCTAssertTrue(echo.changedKeys.isEmpty)
                XCTAssertTrue(echo.conflictedKeys.isEmpty)
                XCTAssertEqual(try MarginPreferenceCatalog.get(key, in: guiDatabase).revision, committedByCLI.revision)
            }
        }
    }

    func testLegacyMigrationFillsOnlyAbsentKeysAndPreservesExistingRawValues() throws {
        try withDatabase { database in
            let invalidDefinition = try MarginPreferenceCatalog.definition(for: "reader.pen-width")
            let emptyDefinition = try MarginPreferenceCatalog.definition(for: "reader.highlighter-width")
            database.setSetting("legacy-invalid-number", forKey: invalidDefinition.storageKey)
            database.setSetting("", forKey: emptyDefinition.storageKey)
            let explicitDefault = try MarginPreferenceCatalog.set("reader.stroke-opacity", value: "0.92", in: database)
            let existingDock = try MarginPreferenceCatalog.set("reader.pen-dock", value: "leading", in: database)

            let result = try MarginPreferenceCatalog.migrateLegacyUserDefaults([
                "reader.pen-width": .number(5.0),
                "reader.highlighter-width": .number(20.0),
                "reader.stroke-opacity": .number(0.5),
                "reader.pen-dock": .string("bottom"),
                "excerpt.continuous": .boolean(true)
            ], in: database)

            XCTAssertEqual(result.changedKeys, ["excerpt.continuous"])
            XCTAssertTrue(result.conflictedKeys.isEmpty)
            XCTAssertEqual(try MarginPreferenceCatalog.get("reader.pen-width", in: database).storedValue, "legacy-invalid-number")
            XCTAssertEqual(try MarginPreferenceCatalog.get("reader.highlighter-width", in: database).storedValue, "")
            let opacity = try MarginPreferenceCatalog.get("reader.stroke-opacity", in: database)
            XCTAssertEqual(opacity.value, explicitDefault.value)
            XCTAssertEqual(opacity.revision, explicitDefault.revision)
            let dock = try MarginPreferenceCatalog.get("reader.pen-dock", in: database)
            XCTAssertEqual(dock.value, existingDock.value)
            XCTAssertEqual(dock.revision, existingDock.revision)
            XCTAssertEqual(try MarginPreferenceCatalog.get("excerpt.continuous", in: database).value, .boolean(true))
        }
    }

    func testLegacyMigrationAndNormalizedNoOpEchoKeepRevisionsStable() throws {
        try withDatabase { database in
            let key = "reader.pen-width"
            let first = try MarginPreferenceCatalog.migrateLegacyUserDefaults([key: .integer(3)], in: database)
            XCTAssertEqual(first.changedKeys, [key])
            let migrated = try XCTUnwrap(first.records.first { $0.key == key })
            XCTAssertEqual(migrated.value, .number(3.0))
            XCTAssertNotNil(migrated.revision)

            let repeatedMigration = try MarginPreferenceCatalog.migrateLegacyUserDefaults([key: .number(9.0)], in: database)
            XCTAssertTrue(repeatedMigration.changedKeys.isEmpty)
            XCTAssertTrue(repeatedMigration.conflictedKeys.isEmpty)
            XCTAssertEqual(try MarginPreferenceCatalog.get(key, in: database).revision, migrated.revision)
            XCTAssertEqual(try MarginPreferenceCatalog.get(key, in: database).value, .number(3.0))

            let equalEcho = try MarginPreferenceCatalog.persistLegacyUserDefaultsChanges(
                [key: .integer(3)], expected: [key: migrated], in: database
            )
            XCTAssertTrue(equalEcho.changedKeys.isEmpty)
            XCTAssertTrue(equalEcho.conflictedKeys.isEmpty)
            XCTAssertEqual(try MarginPreferenceCatalog.get(key, in: database).revision, migrated.revision)

            let changed = try MarginPreferenceCatalog.persistLegacyUserDefaultsChanges(
                [key: .number(4.5)], expected: [key: migrated], in: database
            )
            XCTAssertEqual(changed.changedKeys, [key])
            XCTAssertTrue(changed.conflictedKeys.isEmpty)
            let current = try XCTUnwrap(changed.records.first { $0.key == key })
            XCTAssertEqual(current.value, .number(4.5))
            XCTAssertNotEqual(current.revision, migrated.revision)

            let repeatedGUIWrite = try MarginPreferenceCatalog.persistLegacyUserDefaultsChanges(
                [key: .number(4.5)], expected: [key: current], in: database
            )
            XCTAssertTrue(repeatedGUIWrite.changedKeys.isEmpty)
            XCTAssertTrue(repeatedGUIWrite.conflictedKeys.isEmpty)
            XCTAssertEqual(try MarginPreferenceCatalog.get(key, in: database).revision, current.revision)
        }
    }

    func testInvalidScalarValuesAndUnknownKeysLeavePersistedPreferencesUntouched() throws {
        try withDatabase { database in
            try MarginPreferenceCatalog.set("theme", value: "softGray", in: database)
            try MarginPreferenceCatalog.set("reader.zoom", value: "1.25", in: database)
            try MarginPreferenceCatalog.set("excerpt.color", value: "7", in: database)
            try MarginPreferenceCatalog.set("excerpt.recall-mask", value: "true", in: database)
            let before = try encodedRecords(in: database)

            let invalid: [(String, String)] = [
                ("reader.zoom", "NaN"),
                ("reader.zoom", "inf"),
                ("reader.zoom", "0.1"),
                ("reader.zoom", "5.1"),
                ("excerpt.color", "16"),
                ("excerpt.color", "2.5"),
                ("excerpt.recall-mask", "sometimes"),
                ("theme", "unknown-theme"),
                ("missing.preference", "true")
            ]
            for (key, value) in invalid {
                XCTAssertThrowsError(try MarginPreferenceCatalog.set(key, value: value, in: database), key)
                XCTAssertEqual(try encodedRecords(in: database), before, "Rejected input changed a value or revision: \(key)=\(value)")
            }
        }
    }

    func testResetValidatesTheWholeSelectionBeforeChangingAnyPreference() throws {
        try withDatabase { database in
            try MarginPreferenceCatalog.set("theme", value: "darkBlack", in: database)
            try MarginPreferenceCatalog.set("reader.zoom", value: "1.75", in: database)
            let before = try encodedRecords(in: database)

            XCTAssertThrowsError(try MarginPreferenceCatalog.reset(["theme", "missing.preference", "reader.zoom"], in: database))
            XCTAssertEqual(try encodedRecords(in: database), before)
            XCTAssertThrowsError(try MarginPreferenceCatalog.reset([], in: database))
            XCTAssertEqual(try encodedRecords(in: database), before)

            let reset = try MarginPreferenceCatalog.reset(["theme", "reader.zoom"], in: database)
            XCTAssertEqual(Set(reset.map(\.key)), ["theme", "reader.zoom"])
            let observer = try MarginDatabase(path: database.databasePath)
            for key in ["theme", "reader.zoom"] {
                let record = try MarginPreferenceCatalog.get(key, in: observer)
                XCTAssertEqual(record.value, record.defaultValue)
                XCTAssertEqual(record.source, "stored")
            }
        }
    }

    func testScalarPreferencesPersistAcrossConnectionsAndKeepNativeJSONTypes() throws {
        try withDatabase { database in
            let cases: [(String, MarginPreferenceValue)] = [
                ("theme", .string("softGray")),
                ("excerpt.recall-mask", .boolean(true)),
                ("excerpt.color", .integer(7)),
                ("reader.zoom", .number(1.25))
            ]
            for (key, value) in cases {
                try MarginPreferenceCatalog.set(key, value: value.storageValue, in: database)
            }

            let observer = try MarginDatabase(path: database.databasePath)
            for (key, expected) in cases {
                let record = try MarginPreferenceCatalog.get(key, in: observer)
                XCTAssertEqual(record.value, expected)
                XCTAssertEqual(record.source, "stored")
                XCTAssertNotNil(record.revision)
                let data = try JSONEncoder().encode(record.value)
                let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                switch expected {
                case .string(let value):
                    XCTAssertEqual(object as? String, value)
                case .boolean(let value):
                    let number = try XCTUnwrap(object as? NSNumber)
                    XCTAssertEqual(CFGetTypeID(number), CFBooleanGetTypeID())
                    XCTAssertEqual(number.boolValue, value)
                case .integer(let value):
                    let number = try XCTUnwrap(object as? NSNumber)
                    XCTAssertNotEqual(CFGetTypeID(number), CFBooleanGetTypeID())
                    XCTAssertEqual(number.intValue, value)
                case .number(let value):
                    let number = try XCTUnwrap(object as? NSNumber)
                    XCTAssertNotEqual(CFGetTypeID(number), CFBooleanGetTypeID())
                    XCTAssertEqual(number.doubleValue, value, accuracy: 0.000001)
                }
            }
        }
    }

    func testNondefaultStoreInitializationAndReloadNeverMirrorNineLegacyKeys() throws {
        try withHeadlessApplication {
            try withDatabase { database in
                try withConflictingLegacyDefaults(in: database) { probe in
                    let store = MarginWorkspaceStore(database: database)
                    // Check while the store is alive, before any enclosing snapshot scope could restore globals.
                    probe.inspect()
                    XCTAssertTrue(probe.violations.isEmpty)
                    store.reloadAll()
                    probe.inspect()
                    XCTAssertTrue(probe.violations.isEmpty)
                    for item in legacyCases {
                        XCTAssertEqual(
                            try MarginPreferenceCatalog.get(item.key, in: database).value,
                            item.databaseValue,
                            "Injected stores must not migrate conflicting global values over their own database."
                        )
                    }

                    let emptyPath = URL(fileURLWithPath: database.databasePath)
                        .deletingLastPathComponent().appendingPathComponent("empty.sqlite").path
                    let emptyDatabase = try MarginDatabase(path: emptyPath)
                    for item in legacyCases {
                        let record = try MarginPreferenceCatalog.get(item.key, in: emptyDatabase)
                        XCTAssertEqual(record.value, record.defaultValue)
                        XCTAssertNil(record.storedValue, "Reading defaults must not materialize global values in another database.")
                    }
                }
            }
        }
    }

    func testSnapshotCloneKeepsLegacyDefaultsAndSourcePreferencesIsolatedDuringUse() throws {
        try withHeadlessApplication {
            try withDatabase { source in
                try MarginPreferenceCatalog.set("reader.zoom", value: "1.25", in: source)
                try withConflictingLegacyDefaults(in: source) { probe in
                    let sourceBefore = try encodedRecords(in: source)
                    let previousDBEnvironment = getenv("AEXUS_MARGIN_DB").map { String(cString: $0) }
                    var cloneDirectory: URL?
                    try HeadlessUISnapshotEngine.withIsolatedSnapshotStore(
                        sourceDatabasePath: source.databasePath,
                        sourceMediaDirectoryURL: nil,
                        isDemo: false
                    ) { clone, directory in
                        cloneDirectory = directory
                        // The clone deliberately becomes AEXUS_MARGIN_DB; this must not classify it as a live default store.
                        probe.inspect()
                        XCTAssertTrue(probe.violations.isEmpty)
                        XCTAssertNotEqual(clone.database.databasePath, source.databasePath)
                        for item in legacyCases {
                            XCTAssertEqual(try MarginPreferenceCatalog.get(item.key, in: clone.database).value, item.databaseValue)
                        }
                        try MarginPreferenceCatalog.set("reader.pen-width", value: "9.5", in: clone.database)
                        try MarginPreferenceCatalog.set("reader.zoom", value: "2.25", in: clone.database)
                        clone.reloadAll()
                        XCTAssertEqual(clone.readerZoomScale, 2.25, accuracy: 0.000001)
                        probe.inspect()
                        XCTAssertTrue(probe.violations.isEmpty)
                    }
                    XCTAssertEqual(try encodedRecords(in: source), sourceBefore)
                    XCTAssertEqual(getenv("AEXUS_MARGIN_DB").map { String(cString: $0) }, previousDBEnvironment)
                    if let cloneDirectory {
                        XCTAssertFalse(FileManager.default.fileExists(atPath: cloneDirectory.path))
                    }
                    probe.inspect()
                    XCTAssertTrue(probe.violations.isEmpty)
                }
            }
        }
    }
}
