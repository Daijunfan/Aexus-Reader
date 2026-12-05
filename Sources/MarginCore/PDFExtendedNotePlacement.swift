import Foundation

/// Global layout of the writing gutter, shared by the GUI and file exporters.
public struct PDFExtendedNotePlacement: Hashable, Sendable {
    public let opensMargin: Bool
    public let preferredWidth: Double

    public init(opensMargin: Bool = false, preferredWidth: Double = 0) {
        self.opensMargin = opensMargin
        self.preferredWidth = preferredWidth
    }

    public init(database: MarginDatabase) throws {
        opensMargin = try PDFExtendedNote.defaultMode(in: database) == .margin
        let record = try MarginPreferenceCatalog.get("reader.extended-note-margin-width", in: database)
        preferredWidth = Double(record.value.storageValue) ?? 0
    }

    public func displayMode(for mode: PDFExtendedNote.Mode) -> PDFExtendedNote.Mode {
        opensMargin && mode == .collapsed ? .margin : mode
    }

    public func width(for sourceWidth: Double) -> Double {
        preferredWidth > 0 ? preferredWidth : min(320, max(180, sourceWidth * 0.45))
    }
}

public extension PDFExtendedNote {
    static func defaultMode(in database: MarginDatabase) throws -> Mode {
        let value = try MarginPreferenceCatalog.get("reader.extended-note-mode", in: database).value.storageValue
        return value == Mode.margin.rawValue ? .margin : .embedded
    }
}

public extension MarginWorkspaceStore {
    var pdfExtendedPlacement: PDFExtendedNotePlacement {
        PDFExtendedNotePlacement(opensMargin: pdfExtendedDefaultMode == .margin, preferredWidth: pdfExtendedMarginWidth)
    }
}
