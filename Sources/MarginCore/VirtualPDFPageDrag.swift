import AppKit
import Foundation

public extension VirtualPDFSelection {
    static func itemProvider(for selections: [Self]) -> NSItemProvider {
        if selections.count == 1 { return selections[0].dragProvider() }
        let item = NSItemProvider()
        guard !selections.isEmpty else { return item }
        item.registerDataRepresentation(forTypeIdentifier: dragType.identifier, visibility: .ownProcess) { complete in
            do { complete(try JSONEncoder().encode(selections), nil) }
            catch { complete(nil, error) }
            return nil
        }
        return item
    }

    static func pasteboardItem(for selections: [Self]) -> NSPasteboardItem? {
        guard !selections.isEmpty, let data = try? JSONEncoder().encode(selections) else { return nil }
        let item = NSPasteboardItem()
        item.setData(data, forType: NSPasteboard.PasteboardType(dragType.identifier))
        return item
    }

    /// SwiftUI can deliver either one packed AppKit drag or several independent
    /// providers. Preserve the sender's order even when their loads finish at different times.
    @discardableResult
    static func acceptOrderedDrop(_ providers: [NSItemProvider], perform: @escaping @MainActor ([Self]) -> Void) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(dragType.identifier) }
        guard !matching.isEmpty else { return false }
        Task { @MainActor in
            var rows: [Self] = []
            for provider in matching {
                let data: Data? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: dragType.identifier) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                guard let data else { return }
                if let batch = try? JSONDecoder().decode([Self].self, from: data), !batch.isEmpty { rows += batch }
                else if let row = try? JSONDecoder().decode(Self.self, from: data) { rows.append(row) }
                else { return }
            }
            perform(rows)
        }
        return true
    }
}

public extension MarginWorkspaceStore {
    @discardableResult
    func acceptVirtualPDFDrop(_ providers: [NSItemProvider], mode: VirtualPDFEditorRequest.Mode,
                             afterDrop: @escaping @MainActor () -> Void = {}) -> Bool {
        let route = activeRoute
        return VirtualPDFSelection.acceptOrderedDrop(providers) { [weak self] selections in
            guard let self, self.activeRoute == route else { return }
            switch route {
            case .studySet, .documentReader: break
            default: return
            }
            if case .append(let id) = mode {
                guard self.mountedDocuments.contains(where: { $0.id == id && $0.format == .pdf && !$0.isTrashed }) else { return }
            }
            afterDrop()
            self.virtualPDFEditorRequest = .init(mode: mode, selections: selections)
        }
    }
}
