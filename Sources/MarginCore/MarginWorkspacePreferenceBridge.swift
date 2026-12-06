import Foundation
import CoreFoundation
import Combine

/// The synchronous policy is an explicit lifetime choice for disposable snapshot
/// stores. GUI and ordinary injected test stores retain background persistence.
public enum MarginPreferencePersistencePolicy: Sendable, Equatable {
    case background
    case synchronous
}

// Preference I/O shares one scoped worker; the store remains the MainActor state owner.
extension MarginWorkspaceStore {
    /// Acknowledges explicit CLI controls only after database persistence and live state agree.
    /// Older queued GUI gesture samples cannot supersede the newly committed revision.
    func applyReaderControlPreferences(_ values: [String: String]) throws {
        let records = try performMutation {
            try MarginPreferenceCatalog.set(values, in: database)
        }
        for record in records {
            pendingPreferenceValues.removeValue(forKey: record.key)
            pendingPreferenceExpected.removeValue(forKey: record.key)
            preferencePersistenceFailures.removeValue(forKey: record.key)
        }
        restorePreference {
            _ = MarginPreferenceCatalog.applyWorkspaceChanges(
                to: self, records: records, previous: [:], mirrorLegacyUserDefaults: false
            )
        }
        if values["reader.zoom"] != nil {
            syncActiveReaderViewportZoom(readerZoomScale)
        }
        rememberPreferenceRecords(records)
    }

    func persistWorkspacePreference(_ key: String, value: String, rollback: () -> Void) {
        guard !isApplyingRepositorySnapshot else { return }
        do {
            let record = try performMutation {
                try MarginPreferenceCatalog.set(key, value: value, in: database)
            }
            rememberPreferenceRecords([record])
        } catch {
            restorePreference(rollback)
            preferenceTokens.removeValue(forKey: key)
            reloadAllInBackground()
            showToast("偏好保存失败：\(error.localizedDescription)")
        }
    }

    /// The background gesture path validates and publishes without touching SQLite.
    func queueWorkspacePreference(_ key: String, value: String, rollback: () -> Void) {
        guard !isApplyingRepositorySnapshot else { return }
        let parsed: MarginPreferenceValue
        do {
            parsed = try MarginPreferenceCatalog.definition(for: key).parse(value)
        } catch {
            restorePreference(rollback)
            showToast("偏好设置无效：\(error.localizedDescription)")
            return
        }
        guard let expected = pendingPreferenceExpected[key]
                ?? inFlightPreferenceExpected[key] ?? preferenceRecords[key] else {
            let error = MarginPreferenceError.persistenceFailed(key)
            preferencePersistenceFailures[key] = error
            restorePreference(rollback)
            reloadAllInBackground()
            showToast("偏好保存失败：\(error.localizedDescription)")
            return
        }
        if preferencePersistencePolicy == .synchronous {
            persistSynchronousPreference(key, value: parsed, expected: expected, rollback: rollback)
            return
        }
        pendingPreferenceValues[key] = parsed
        if pendingPreferenceExpected[key] == nil { pendingPreferenceExpected[key] = expected }
        // Reject older repository reads without publishing a content/layout mutation
        // for each reader or mind-map zoom sample.
        invalidatePreferenceSnapshot()
        schedulePreferencePersistence(captureLegacy: false)
    }

    /// Snapshot callers cannot await before deleting their temporary database.
    /// Use the same typed CAS contract, with no debounce or worker to outlive them.
    private func persistSynchronousPreference(
        _ key: String,
        value: MarginPreferenceValue,
        expected: MarginPreferenceRecord,
        rollback: () -> Void
    ) {
        do {
            let result = try performMutation {
                try MarginPreferenceCatalog.persistPreferenceChanges(
                    [key: value], expected: [key: expected], in: database
                )
            }
            for record in result.records {
                if result.conflictedKeys.contains(record.key) {
                    preferenceRecords[record.key] = record
                    preferenceTokens.removeValue(forKey: record.key)
                    restoreZoomPreference(record)
                } else {
                    preferencePersistenceFailures.removeValue(forKey: record.key)
                    rememberPreferenceRecords([record])
                }
            }
        } catch {
            preferencePersistenceFailures[key] = error
            restorePreference(rollback)
            showToast("偏好保存失败：\(error.localizedDescription)")
        }
    }

    private func restoreZoomPreference(_ record: MarginPreferenceRecord) {
        let numericKeys = ["reader.zoom", "map.zoom", "reader.brightness",
                           "reader.epub-font-size", "reader.epub-line-spacing",
                           "reader.epub-paragraph-spacing", "reader.epub-margin"]
        guard numericKeys.contains(record.key),
              let definition = try? MarginPreferenceCatalog.definition(for: record.key),
              let parsed = try? definition.parse(record.value.storageValue),
              case .number(let value) = parsed else { return }
        restorePreference {
            switch record.key {
            case "reader.zoom": readerZoomScale = value
            case "reader.brightness": readerBrightness = value
            case "reader.epub-font-size": readerEPUBFontSize = value
            case "reader.epub-line-spacing": readerEPUBLineSpacing = value
            case "reader.epub-paragraph-spacing": readerEPUBParagraphSpacing = value
            case "reader.epub-margin": readerEPUBMargin = value
            default: mindMapZoomScale = value
            }
        }
    }

    private func restorePreference(_ rollback: () -> Void) {
        let wasApplyingSnapshot = isApplyingRepositorySnapshot
        isApplyingRepositorySnapshot = true
        defer { isApplyingRepositorySnapshot = wasApplyingSnapshot }
        rollback()
    }

    private func rememberPreferenceRecords(_ records: [MarginPreferenceRecord]) {
        for record in records {
            preferenceRecords[record.key] = record
            if record.storedValue != nil {
                let raw = record.value.storageValue
                preferenceTokens[record.key] = record.revision.map { $0 + ":" + raw } ?? raw
            } else {
                preferenceTokens.removeValue(forKey: record.key)
            }
        }
    }

    /// Read only the application's persistent domain, excluding registered fallback defaults.
    func persistedLegacyPreferenceValues() -> [String: MarginPreferenceValue] {
        let domainName = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let domain = UserDefaults.standard.persistentDomain(forName: domainName) ?? [:]
        var values: [String: MarginPreferenceValue] = [:]
        for definition in MarginPreferenceCatalog.legacyUserDefaultsDefinitions {
            guard let object = domain[definition.storageKey] else { continue }
            let raw: String
            if let text = object as? String { raw = text }
            else if let number = object as? NSNumber {
                if (definition.kind == .number || definition.kind == .integer),
                   CFGetTypeID(number) == CFBooleanGetTypeID() { continue }
                raw = number.stringValue
            } else { continue }
            if let value = try? definition.parse(raw) { values[definition.key] = value }
        }
        return values
    }

    func migrateLegacyPreferencesIfNeeded() {
        guard mirrorsLegacyUserDefaults else { return }
        captureLegacyPreferenceChanges()
        startPreferenceWorker(values: legacyObservedValues, expected: preferenceRecords, migration: true)
    }

    func registerLegacyPreferenceObserver() {
        guard mirrorsLegacyUserDefaults else { return }
        legacyDefaultsObservation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.schedulePreferencePersistence()
                }
            }
    }

    private func samePreferenceVersion(_ lhs: MarginPreferenceRecord?, _ rhs: MarginPreferenceRecord?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (left?, right?):
            return left.storedValue == right.storedValue && left.revision == right.revision
        default: return false
        }
    }

    /// Capture before a delayed notification or repository mirror can change the baseline.
    private func captureLegacyPreferenceChanges() {
        guard mirrorsLegacyUserDefaults else { return }
        let values = persistedLegacyPreferenceValues()
        for definition in MarginPreferenceCatalog.legacyUserDefaultsDefinitions {
            let key = definition.key
            guard let value = values[key] else {
                // Invalid/absent objects are not catalog resets (notably numeric CFBooleans).
                legacyObservedValues.removeValue(forKey: key)
                pendingPreferenceValues.removeValue(forKey: key)
                pendingPreferenceExpected.removeValue(forKey: key)
                continue
            }
            guard legacyObservedValues[key] != value else { continue }
            legacyObservedValues[key] = value
            // A protected snapshot may be newer than the value actually shown to the user.
            guard let expected = inFlightPreferenceExpected[key] ?? preferenceRecords[key] else { continue }
            pendingPreferenceValues[key] = value
            if pendingPreferenceExpected[key] == nil { pendingPreferenceExpected[key] = expected }
        }
    }

    private func schedulePreferencePersistence(captureLegacy: Bool = true) {
        if captureLegacy { captureLegacyPreferenceChanges() }
        guard legacyMigrationCompleted, !pendingPreferenceValues.isEmpty,
              preferencePersistenceTask == nil, preferenceWorker == nil else { return }
        preferencePersistenceTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.preferencePersistenceTask = nil
            self.drainPreferenceChanges()
        }
    }

    private func drainPreferenceChanges() {
        guard legacyMigrationCompleted, preferenceWorker == nil,
              !isApplyingRepositorySnapshot else { return }
        captureLegacyPreferenceChanges()
        var values: [String: MarginPreferenceValue] = [:]
        var expected: [String: MarginPreferenceRecord] = [:]
        var discarded = false
        for (key, value) in pendingPreferenceValues {
            if let baseline = pendingPreferenceExpected[key],
               samePreferenceVersion(baseline, preferenceRecords[key]) {
                values[key] = value
                expected[key] = baseline
            } else {
                preferenceTokens.removeValue(forKey: key)
                discarded = true
            }
        }
        pendingPreferenceValues.removeAll()
        pendingPreferenceExpected.removeAll()
        if discarded { reloadAllInBackground() }
        guard !values.isEmpty else { return }
        startPreferenceWorker(values: values, expected: expected, migration: false)
    }

    /// Wait for actual worker completion, including coalesced edits and startup migration.
    /// Cancelling one waiter does not cancel shared writes; failures remain scoped by key.
    public func flushPendingPreferences() async throws {
        while true {
            try Task.checkCancellation()
            preferencePersistenceTask?.cancel()
            preferencePersistenceTask = nil
            captureLegacyPreferenceChanges()
            drainPreferenceChanges()
            if let completion = preferenceCompletionTask {
                await completion.value
                continue
            }
            if let key = preferencePersistenceFailures.keys.sorted().first,
               let error = preferencePersistenceFailures[key] {
                throw error
            }
            guard preferenceWorker == nil, pendingPreferenceValues.isEmpty else {
                throw MarginPreferenceError.persistenceFailed("pending preferences")
            }
            return
        }
    }

    private func startPreferenceWorker(
        values: [String: MarginPreferenceValue],
        expected: [String: MarginPreferenceRecord],
        migration: Bool
    ) {
        guard preferenceWorker == nil else { return }
        preferenceWorkerGeneration &+= 1
        let generation = preferenceWorkerGeneration
        let database = self.database
        inFlightPreferenceValues = values
        if migration {
            // Startup suppresses every legacy mirror, including keys absent from its input.
            let legacyKeys = Set(MarginPreferenceCatalog.legacyUserDefaultsDefinitions.map(\.key))
            inFlightPreferenceExpected = expected.filter { legacyKeys.contains($0.key) }
        } else {
            inFlightPreferenceExpected = expected.filter { values[$0.key] != nil }
        }
        let worker = Task.detached(priority: .utility) {
            () throws -> MarginPreferenceSyncResult in
            try Task.checkCancellation()
            let result: MarginPreferenceSyncResult
            if migration {
                result = try MarginPreferenceCatalog.migrateLegacyUserDefaults(values, in: database)
            } else {
                result = try MarginPreferenceCatalog.persistPreferenceChanges(
                    values, expected: expected, in: database
                )
            }
            // Cancellation cannot interrupt an already executing SQLite transaction.
            try Task.checkCancellation()
            return result
        }
        preferenceWorker = worker
        preferenceCompletionTask = Task { @MainActor [weak self] in
            do {
                let result = try await worker.value
                guard !Task.isCancelled, let self, self.preferenceWorkerGeneration == generation else { return }
                self.finishPreferenceWorker(result, migration: migration)
            } catch {
                guard !Task.isCancelled, let self, self.preferenceWorkerGeneration == generation else { return }
                self.finishPreferenceWorker(nil, migration: migration, error: error)
            }
        }
    }

    private func finishPreferenceWorker(
        _ result: MarginPreferenceSyncResult?, migration: Bool, error: Error? = nil
    ) {
        captureLegacyPreferenceChanges()
        if let result {
            for record in result.records {
                let key = record.key
                let baseline = inFlightPreferenceExpected[key]
                let current = preferenceRecords[key]
                let canPublish = samePreferenceVersion(current, baseline) || samePreferenceVersion(current, record)
                let conflicted = result.conflictedKeys.contains(key)
                if !conflicted {
                    preferencePersistenceFailures.removeValue(forKey: key)
                    if canPublish {
                        // Observed records have not necessarily been applied to the visible UI.
                        preferenceRecords[key] = record
                    }
                }
                if pendingPreferenceValues[key] != nil, samePreferenceVersion(pendingPreferenceExpected[key], baseline) {
                    if !conflicted && canPublish && result.changedKeys.contains(key) {
                        // Only this worker's proven commit may advance a later local edit's baseline.
                        pendingPreferenceExpected[key] = record
                    } else if conflicted || !canPublish || !samePreferenceVersion(record, baseline) {
                        pendingPreferenceValues.removeValue(forKey: key)
                        pendingPreferenceExpected.removeValue(forKey: key)
                    }
                }
            }
            if !result.changedKeys.isEmpty {
                suppressDarwinUntilUptimeNs = DispatchTime.now().uptimeNanoseconds + 60_000_000
                // A committed preference invalidates captured reads, not study content.
                invalidatePreferenceSnapshot()
            }
        } else if let error {
            // Do not retry an uncertain/failed write indefinitely or erase it with another key's success.
            for key in inFlightPreferenceValues.keys {
                preferencePersistenceFailures[key] = error
                if pendingPreferenceValues[key] == nil,
                   let record = preferenceRecords[key] ?? inFlightPreferenceExpected[key] {
                    // The persisted-only snapshot mirror skips absent records.
                    // A failed first zoom write must still restore its typed default.
                    restoreZoomPreference(record)
                }
            }
        }
        for key in inFlightPreferenceValues.keys { preferenceTokens.removeValue(forKey: key) }
        inFlightPreferenceValues.removeAll()
        inFlightPreferenceExpected.removeAll()
        preferenceWorker = nil
        preferenceCompletionTask = nil
        if migration {
            legacyMigrationCompleted = true
            // Initial snapshots intentionally skipped every legacy mirror.
            for definition in MarginPreferenceCatalog.legacyUserDefaultsDefinitions {
                preferenceTokens.removeValue(forKey: definition.key)
            }
        }
        if let error { showToast("偏好同步失败：\(error.localizedDescription)") }
        // Reconcile from a fresh read; an old worker capture is never directly applied to the UI.
        reloadAllInBackground()
        drainPreferenceChanges()
    }

    func applyPreferenceSnapshot(_ records: [MarginPreferenceRecord]) {
        captureLegacyPreferenceChanges()
        let incoming = Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0) })
        for key in Array(pendingPreferenceValues.keys) where inFlightPreferenceValues[key] == nil {
            if !samePreferenceVersion(pendingPreferenceExpected[key], incoming[key]) {
                pendingPreferenceValues.removeValue(forKey: key)
                pendingPreferenceExpected.removeValue(forKey: key)
                preferenceTokens.removeValue(forKey: key)
            }
        }
        // A snapshot may observe our commit before its completion Task gets a MainActor turn.
        let protected = Set(pendingPreferenceValues.keys).union(inFlightPreferenceValues.keys)
        let oldTokens = preferenceTokens
        let applicable = records.filter { !protected.contains($0.key) }
        let mirror = mirrorsLegacyUserDefaults && legacyMigrationCompleted
        preferenceRecords = incoming
        if mirror {
            for definition in MarginPreferenceCatalog.legacyUserDefaultsDefinitions {
                guard !protected.contains(definition.key), let record = incoming[definition.key],
                      record.storedValue != nil,
                      let value = try? definition.parse(record.value.storageValue) else { continue }
                let token = record.revision.map { $0 + ":" + value.storageValue } ?? value.storageValue
                if oldTokens[definition.key] != token {
                    legacyObservedValues[definition.key] = value
                }
            }
        }
        var appliedTokens = MarginPreferenceCatalog.applyWorkspaceChanges(
            to: self, records: applicable, previous: oldTokens, mirrorLegacyUserDefaults: mirror
        )
        for key in protected { appliedTokens[key] = oldTokens[key] }
        if !mirror {
            for definition in MarginPreferenceCatalog.legacyUserDefaultsDefinitions {
                appliedTokens.removeValue(forKey: definition.key)
            }
        }
        preferenceTokens = appliedTokens
        if !pendingPreferenceValues.isEmpty { schedulePreferencePersistence() }
    }
}
