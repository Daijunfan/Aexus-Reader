import CoreGraphics
import AexusCore

public struct DefaultMindMapLayoutStrategy: MindMapLayoutStrategy {
    public init() {}

    public func computeLayout(
        style: MindMapLayoutStyle,
        nodes: [MindMapNode],
        origin: CGPoint
    ) -> [MindMapNode] {
        AdvancedMindMapLayoutEngine.computeBuiltinLayout(
            style: style,
            nodes: nodes,
            origin: origin
        )
    }
}
