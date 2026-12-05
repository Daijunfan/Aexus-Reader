import SwiftUI
import MarginCore

@MainActor
public final class MindMapEngineBridgeRegistry {
    public static let shared = MindMapEngineBridgeRegistry()
    public var makeCanvasView: ((MarginWorkspaceStore) -> AnyView)?
    public var makeOutlineView: ((MarginWorkspaceStore) -> AnyView)?
    public var makeCardInspectorView: ((MarginWorkspaceStore, String) -> AnyView)?
    public var makeFilterAndBreadcrumbBar: ((MarginWorkspaceStore) -> AnyView)?
    private init() {}
}

public struct MindMapCanvasHostView: View {
    @ObservedObject public var store: MarginWorkspaceStore

    public init(store: MarginWorkspaceStore) {
        self.store = store
        MindMapCanvasBootstrap.register()
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    public var body: some View {
        if let custom = MindMapEngineBridgeRegistry.shared.makeCanvasView {
            custom(store)
        } else {
            MindMapCanvasView(store: store)
        }
    }
}

public struct OutlineStudioHostView: View {
    @ObservedObject public var store: MarginWorkspaceStore

    public init(store: MarginWorkspaceStore) {
        self.store = store
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    public var body: some View {
        if let custom = MindMapEngineBridgeRegistry.shared.makeOutlineView {
            custom(store)
        } else {
            OutlineStudioView(store: store)
        }
    }
}

public struct RichCardInspectorHostView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public let nodeID: String

    public init(store: MarginWorkspaceStore, nodeID: String) {
        self.store = store
        self.nodeID = nodeID
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    public var body: some View {
        if let custom = MindMapEngineBridgeRegistry.shared.makeCardInspectorView {
            custom(store, nodeID)
        } else {
            RichCardEditorView(store: store, nodeID: nodeID)
        }
    }
}

public enum MindMapEngineServices {
    public static func computeLayout(
        style: MindMapLayoutStyle,
        nodes: [MindMapNode],
        origin: CGPoint = CGPoint(x: 80, y: 120)
    ) -> [MindMapNode] {
        let strategy: any MindMapLayoutStrategy =
            MarginProviders.mindMapLayouts.allProviders.first
            ?? DefaultMindMapLayoutStrategy()
        return strategy.computeLayout(style: style, nodes: nodes, origin: origin)
    }
}
