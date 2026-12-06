import AppKit
import SwiftUI

/// Clean-room icon asset registry. All UI chrome renders through native SwiftUI
/// vector paths and SF Symbols (`MarginMN4Icon`), with no bundled third-party
/// bitmap icon packs.
public enum MarginMN4NativeAssets {
    public static func image(named name: String) -> NSImage? { nil }
    public static var isAvailable: Bool { false }
}

public struct MarginMN4NativeGlyph: View {
    public let name: String
    public var size: CGFloat
    public var template: Bool

    public init(name: String, size: CGFloat = 18, template: Bool = true) {
        self.name = name
        self.size = size
        self.template = template
    }

    public var body: some View {
        Color.clear.frame(width: size, height: size)
    }
}
