import AppKit
import PDFKit
import MarginCore

/// Observed PDFKit state at capture time, independent from the requested Store settings.
public struct HeadlessPDFViewState: Codable, Equatable, Sendable {
    public let mode: String
    public let direction: String
    public let scaleFactor: Double?
    public let pageCount: Int
    public let pageIndex: Int?
    public let viewportWidth: Double
    public let viewportHeight: Double
    public let visiblePageIndices: [Int]
}

@MainActor
enum HeadlessNativeReaderInspection {
    static func capture(in root: NSView) -> [HeadlessPDFViewState] {
        var states: [HeadlessPDFViewState] = []
        func visit(_ view: NSView) {
            if let pdf = view as? PDFView, let document = pdf.document,
               pdf.bounds.width > 0, pdf.bounds.height > 0 {
                let mode: String
                switch pdf.displayMode {
                case .singlePageContinuous: mode = "continuous"
                case .singlePage: mode = "singlePage"
                case .twoUp: mode = "twoPage"
                case .twoUpContinuous: mode = "twoPageContinuous"
                @unknown default: mode = "unknown"
                }
                let pageIndex = pdf.currentPage.map { document.index(for: $0) }
                states.append(HeadlessPDFViewState(
                    mode: mode,
                    direction: pdf.displayDirection == .vertical ? "vertical" : "horizontal",
                    scaleFactor: pdf.scaleFactor.isFinite ? Double(pdf.scaleFactor) : nil,
                    pageCount: document.pageCount,
                    pageIndex: pageIndex.flatMap { $0 == NSNotFound ? nil : $0 },
                    viewportWidth: Double(pdf.bounds.width),
                    viewportHeight: Double(pdf.bounds.height),
                    visiblePageIndices: pdf.visiblePages.map { document.index(for: $0) }.filter { $0 != NSNotFound }
                ))
            }
            for child in view.subviews { visit(child) }
        }
        visit(root)
        return states
    }

    static func issues(scene: HeadlessSnapshotScene, expectedMode: ReaderDisplayMode,
                       states: [HeadlessPDFViewState]) -> [String] {
        guard scene.isDocumentReaderScene else { return [] }
        guard let primary = states.max(by: {
            $0.viewportWidth * $0.viewportHeight < $1.viewportWidth * $1.viewportHeight
        }) else { return ["native_pdf_view_missing"] }
        var issues: [String] = []
        if primary.mode != expectedMode.rawValue {
            issues.append("native_pdf_display_mode_mismatch:" + primary.mode + "!=" + expectedMode.rawValue)
        }
        let expectedDirection = expectedMode == .continuous ? "vertical" : "horizontal"
        if primary.direction != expectedDirection {
            issues.append("native_pdf_direction_mismatch:" + primary.direction + "!=" + expectedDirection)
        }
        if primary.scaleFactor.map({ $0 > 0 }) != true {
            issues.append("native_pdf_scale_invalid")
        }
        return issues
    }
}
