import SwiftUI
import AexusCore

@MainActor
public final class MindMapEngineBridgeRegistry {
    public static let shared = MindMapEngineBridgeRegistry()
    public var makeCanvasView: ((AexusWorkspaceStore) -> AnyView)?
    public var makeOutlineView: ((AexusWorkspaceStore) -> AnyView)?
    public var makeCardInspectorView: ((AexusWorkspaceStore, String) -> AnyView)?
    public var makeFilterAndBreadcrumbBar: ((AexusWorkspaceStore) -> AnyView)?
    private init() {}
}

public struct MindMapCanvasHostView: View {
    @ObservedObject public var store: AexusWorkspaceStore

    public init(store: AexusWorkspaceStore) {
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
    @ObservedObject public var store: AexusWorkspaceStore

    public init(store: AexusWorkspaceStore) {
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
    @ObservedObject public var store: AexusWorkspaceStore
    public let nodeID: String

    public init(store: AexusWorkspaceStore, nodeID: String) {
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
            AexusProviders.mindMapLayouts.allProviders.first
            ?? DefaultMindMapLayoutStrategy()
        return strategy.computeLayout(style: style, nodes: nodes, origin: origin)
    }
}
