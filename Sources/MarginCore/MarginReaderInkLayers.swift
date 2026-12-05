import Foundation

public struct ReaderInkLayer: Codable, Hashable, Identifiable, Sendable {
    public static let base = ReaderInkLayer(id: "default", title: "默认手写层")

    public let id: String
    public var title: String

    public init(id: String = UUID().uuidString, title: String) {
        self.id = id
        self.title = title
    }
}

public struct ReaderInkLayerState: Codable, Hashable, Sendable {
    public private(set) var customLayers: [ReaderInkLayer] = []
    public private(set) var activeID = ReaderInkLayer.base.id
    public private(set) var referenceID: String?
    public private(set) var bindsTextboxes = false

    public init() {}

    public var layers: [ReaderInkLayer] { [ReaderInkLayer.base] + customLayers }
    public var activeLayer: ReaderInkLayer {
        customLayers.first { $0.id == activeID } ?? .base
    }

    public func isEditable(_ annotation: PageAnnotation) -> Bool {
        guard let layer = annotation.effectiveInkLayerID else { return true }
        return layer == activeID
    }

    public func displayOpacity(of annotation: PageAnnotation, recalling: Bool) -> Double? {
        if isEditable(annotation) { return 1 }
        if !recalling && annotation.effectiveInkLayerID == referenceID { return 0.35 }
        return nil
    }

    public func annotationsForExport(_ annotations: [PageAnnotation]) -> [PageAnnotation] {
        let active = annotations.filter(isEditable)
        guard let referenceID else { return active }
        let reference = annotations.compactMap { annotation -> PageAnnotation? in
            guard annotation.effectiveInkLayerID == referenceID else { return nil }
            var copy = annotation
            copy.opacity *= 0.35
            return copy
        }
        return reference + active
    }

    /// Choose the writing layer for a newly captured mark. Old text boxes and
    /// new unbound text boxes are shared across the document's layers.
    public func layerForNewAnnotation(_ kind: AnnotationKind) -> String? {
        if kind == .textbox { return bindsTextboxes ? activeID : nil }
        return activeID == ReaderInkLayer.base.id ? nil : activeID
    }

    public enum Edit: Sendable {
        case createOrSelect(String)
        case select(String)
        case overlay(String?)
        case bindTextboxes(Bool)
        case renameOrMerge(id: String, title: String)
        case delete(String)
    }

    enum RemovedLayer {
        case deleted(String)
        case merged(source: String, destination: String)
    }

    enum EditError: LocalizedError {
        case emptyName
        case unavailable

        var errorDescription: String? {
            switch self {
            case .emptyName: return "请输入手写层名称"
            case .unavailable: return "该手写层不可用"
            }
        }
    }

    mutating func apply(_ edit: Edit) throws -> RemovedLayer? {
        switch edit {
        case .createOrSelect(let input):
            let title = try Self.layerTitle(input)
            if let existing = namedLayer(title) {
                select(existing.id)
            } else {
                let layer = ReaderInkLayer(title: title)
                customLayers.append(layer)
                select(layer.id)
            }
        case .select(let id):
            guard contains(id) else { throw EditError.unavailable }
            select(id)
        case .overlay(let id):
            if let id, (!contains(id) || id == activeID) { throw EditError.unavailable }
            referenceID = id
        case .bindTextboxes(let enabled):
            bindsTextboxes = enabled
        case .renameOrMerge(let id, let input):
            let title = try Self.layerTitle(input)
            guard let index = customLayers.firstIndex(where: { $0.id == id }) else { throw EditError.unavailable }
            if let existing = namedLayer(title), existing.id != id {
                customLayers.remove(at: index)
                if referenceID == id { referenceID = existing.id == activeID ? nil : existing.id }
                if activeID == id { select(existing.id) }
                return .merged(source: id, destination: existing.id)
            }
            customLayers[index].title = title
        case .delete(let id):
            guard let index = customLayers.firstIndex(where: { $0.id == id }) else { throw EditError.unavailable }
            customLayers.remove(at: index)
            if referenceID == id { referenceID = nil }
            if activeID == id { select(ReaderInkLayer.base.id) }
            return .deleted(id)
        }
        return nil
    }

    /// Undo the catalog and markings while preserving a newer display choice
    /// that is still available in the restored document.
    func preservingDisplay(from live: Self) -> Self {
        var restored = self
        if restored.contains(live.activeID) { restored.activeID = live.activeID }
        restored.referenceID = live.referenceID.flatMap {
            restored.contains($0) && $0 != restored.activeID ? $0 : nil
        }
        restored.bindsTextboxes = live.bindsTextboxes
        return restored
    }

    mutating func appendCustomLayers(from other: Self) -> [String: String] {
        var ids: [String: String] = [:]
        for original in other.customLayers {
            var uniqueTitle = original.title
            var suffix = 2
            while namedLayer(uniqueTitle) != nil {
                uniqueTitle = "\(original.title) (\(suffix))"
                suffix += 1
            }
            let fresh = ReaderInkLayer(title: uniqueTitle)
            customLayers.append(fresh)
            ids[original.id] = fresh.id
        }
        return ids
    }

    private mutating func select(_ id: String) {
        if referenceID == id { referenceID = nil }
        activeID = id
    }

    private func contains(_ id: String) -> Bool {
        id == ReaderInkLayer.base.id || customLayers.contains { $0.id == id }
    }

    private func namedLayer(_ title: String) -> ReaderInkLayer? {
        layers.first { $0.title.compare(title, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
    }

    private static func layerTitle(_ input: String) throws -> String {
        let title = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw EditError.emptyName }
        return title
    }
}

public extension PageAnnotation {
    var effectiveInkLayerID: String? {
        inkLayerID ?? (kind == .textbox ? nil : ReaderInkLayer.base.id)
    }
}

@MainActor
public extension MarginWorkspaceStore {
    func readerInkLayers(for documentID: String) -> ReaderInkLayerState {
        switch activeRoute {
        case .studySet:
            return activeStudySet?.inkLayersByDocument?[documentID] ?? .init()
        case .documentReader:
            return openReaderDocuments.first { $0.id == documentID }?.inkLayers
                ?? activeDocument.flatMap { $0.id == documentID ? $0.inkLayers : nil } ?? .init()
        case .library, .reviewDeck:
            return .init()
        }
    }

    func editReaderInkLayers(_ edit: ReaderInkLayerState.Edit, documentID: String) {
        guard documentID == activeDocument?.id, let ownerID = readerAnnotationStudySetID else { return }
        let snapshot = MarginUndoManager.shared.makeSnapshot(from: self, actionName: "手写层")
        do {
            let change = try performMutation {
                try database.inTransaction { () throws -> (catalog: Bool, annotations: Bool, study: StudySet?)? in
                    guard var document = database.getDocument(id: documentID), !document.isTrashed else {
                        throw ReaderInkLayerState.EditError.unavailable
                    }
                    var study: StudySet?
                    if !ownerID.isEmpty {
                        guard let current = database.getStudySet(id: ownerID), !current.isTrashed,
                              current.documentIDs.contains(documentID) else { throw ReaderInkLayerState.EditError.unavailable }
                        study = current
                    }
                    let before = ownerID.isEmpty
                        ? (document.inkLayers ?? .init()) : (study?.inkLayersByDocument?[documentID] ?? .init())
                    var after = before
                    let removed = try after.apply(edit)
                    guard before != after else { return nil }
                    if let removed {
                        let scope = ownerID.isEmpty ? database.listDocumentAnnotations(documentID: documentID)
                            : database.listAnnotations(studySetID: ownerID, documentID: documentID)
                        for var annotation in scope {
                            switch removed {
                            case .deleted(let id) where annotation.effectiveInkLayerID == id:
                                try database.deleteAnnotation(id: annotation.id)
                            case .merged(let source, let destination) where annotation.effectiveInkLayerID == source:
                                annotation.inkLayerID = destination
                                try database.upsertAnnotation(annotation)
                            default:
                                break
                            }
                        }
                    }
                    if var study {
                        var states = study.inkLayersByDocument ?? [:]
                        states[documentID] = after == .init() ? nil : after
                        study.inkLayersByDocument = states.isEmpty ? nil : states
                        try database.upsertStudySet(study)
                        return (before.customLayers != after.customLayers, removed != nil, study)
                    } else {
                        document.inkLayers = after == .init() ? nil : after
                        try database.upsertDocument(document)
                    }
                    return (before.customLayers != after.customLayers, removed != nil, nil)
                }
            }
            guard let change else { return }
            if change.catalog, let snapshot { MarginUndoManager.shared.pushSnapshot(snapshot) }
            if ownerID.isEmpty {
                reloadActiveDocumentContents()
            } else if let study = change.study {
                activeStudySet = study
                if let index = studySets.firstIndex(where: { $0.id == ownerID }) {
                    studySets[index] = study
                }
                if change.annotations { annotations = database.listAnnotations(studySetID: ownerID) }
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }
}
