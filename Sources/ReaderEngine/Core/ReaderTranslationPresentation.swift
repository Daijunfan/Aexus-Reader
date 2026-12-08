import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// The system presentation is available from macOS 14.4; unsupported systems
/// omit the action instead of exposing a control that cannot present anything.
public enum ReaderTranslationSupport {
    public static var isAvailable: Bool {
#if canImport(Translation)
        if #available(macOS 14.4, *) {
            return true
        }
#endif
        return false
    }
}

public extension View {
    /// Uses the public Translation/SwiftUI overlay so each selection toolbar
    /// retains its own presentation binding and selected text.
    @ViewBuilder
    nonisolated func readerTranslationPresentation(
        isPresented: Binding<Bool>,
        text: String
    ) -> some View {
#if canImport(Translation)
        if #available(macOS 14.4, *) {
            self.translationPresentation(
                isPresented: isPresented,
                text: text
            )
        } else {
            self
        }
#else
        self
#endif
    }
}
