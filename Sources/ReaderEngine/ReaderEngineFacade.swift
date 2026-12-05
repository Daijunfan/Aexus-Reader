import SwiftUI
import PDFKit
import Vision
import MarginCore

@MainActor
public final class ReaderEngineBridgeRegistry {
    public static let shared = ReaderEngineBridgeRegistry()
    public var makeMainReaderView: ((MarginWorkspaceStore) -> AnyView)?
    public var makeSideDrawerView: ((MarginWorkspaceStore) -> AnyView)?
    public var isFindBarPresented: Bool = false
    public var showFindHandler: (() -> Void)?
    public var showPageJumpHandler: ((String) -> Void)?
    public var findNextHandler: (() -> Void)?
    public var findPreviousHandler: (() -> Void)?
    public var exportPDFFold: (@Sendable (_ documentID: String, _ studySetID: String?, _ foldID: UUID?,
                                         _ destination: URL, _ database: MarginDatabase) throws -> Void)?
    weak var findController: ReaderCoreController?
    private init() {}
}

public struct ReaderEngineHostView: View {
    @ObservedObject public var store: MarginWorkspaceStore

    public init(store: MarginWorkspaceStore) {
        self.store = store
        ReaderAnnotationsBootstrap.installAll()
    }

    public var body: some View {
        if let custom = ReaderEngineBridgeRegistry.shared.makeMainReaderView {
            custom(store)
        } else {
            ReaderAnnotationWorkbenchView(store: store, includeSideDrawer: false)
        }
    }
}

public struct ReaderSideDrawerHostView: View {
    @ObservedObject public var store: MarginWorkspaceStore

    public init(store: MarginWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        if let custom = ReaderEngineBridgeRegistry.shared.makeSideDrawerView {
            custom(store)
        } else {
            ReaderSideDrawerView(store: store)
        }
    }
}

public enum ReaderEngineServices {
    public static func performOfflineOCR(
        filePath: String,
        pageIndex: Int,
        cropRect: CodableRect? = nil,
        scale: CGFloat = 3.0
    ) throws -> (recognizedText: String, croppedImagePath: String?) {
        try VisionOCREngine.performOfflineOCR(
            filePath: filePath,
            pageIndex: pageIndex,
            cropRect: cropRect,
            scale: scale
        )
    }

    public static func extractTOC(filePath: String) -> [TOCItem] {
        let url = URL(fileURLWithPath: filePath)
        if DocumentFormat.detect(from: url) == .epub {
            if let epubTOC = NativeEPUBParser.parseBook(at: url)?.toc, !epubTOC.isEmpty {
                return epubTOC
            }
        }
        let native = DocumentTOCEngine.extractNativeTOC(filePath: filePath)
        if !native.isEmpty { return native }
        return DocumentTOCEngine.extractHeuristicTOC(filePath: filePath)
    }
}
