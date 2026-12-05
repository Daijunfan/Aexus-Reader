import Foundation
import CoreGraphics

/// Immutable inspection output shared by document importers and persistence services.
public struct DocumentImportMetadata: Sendable {
    public let title: String
    public let format: DocumentFormat
    public let pageCount: Int
    public let fileSize: Int64
    public let coverImagePath: String?
    public let pageTexts: [(Int, String)]
    public let renderedFilePath: String?
    public let originalFilePath: String?
    public let conversionWarnings: [String]
    public let mediaInfo: MediaDocumentInfo?

    public init(
        title: String,
        format: DocumentFormat,
        pageCount: Int,
        fileSize: Int64,
        coverImagePath: String? = nil,
        pageTexts: [(Int, String)] = [],
        renderedFilePath: String? = nil,
        originalFilePath: String? = nil,
        conversionWarnings: [String] = [],
        mediaInfo: MediaDocumentInfo? = nil
    ) {
        self.title = title
        self.format = format
        self.pageCount = pageCount
        self.fileSize = fileSize
        self.coverImagePath = coverImagePath
        self.pageTexts = pageTexts
        self.renderedFilePath = renderedFilePath
        self.originalFilePath = originalFilePath
        self.conversionWarnings = conversionWarnings
        self.mediaInfo = mediaInfo
    }
}

public protocol DocumentFormatProvider: Sendable {
    func supports(_ fileURL: URL) -> Bool
    func inspectDocument(
        at fileURL: URL,
        documentID: String,
        mediaDirectory: URL,
        extractPageTextsLimit: Int
    ) throws -> DocumentImportMetadata
}

public protocol ExporterProvider: Sendable {
    associatedtype Options: Sendable
    associatedtype Report: Sendable

    func export(
        format: ExportFormatKind,
        studySetID: String,
        destinationURL: URL,
        database: MarginDatabase,
        options: Options
    ) throws -> Report
}

public protocol ReviewSchedulerProvider: Sendable {
    func scheduleReview(
        card: Flashcard,
        rating: ReviewRating,
        algorithm: ReviewAlgorithm,
        now: Date,
        desiredRetention: Double
    ) -> (updatedCard: Flashcard, log: ReviewLog)
}

public protocol MindMapLayoutStrategy: Sendable {
    func computeLayout(
        style: MindMapLayoutStyle,
        nodes: [MindMapNode],
        origin: CGPoint
    ) -> [MindMapNode]
}

/// Keeps engine-owned export options and reports intact across the Core boundary.
public struct AnyExporterProvider<Options: Sendable, Report: Sendable>: ExporterProvider {
    private let performExport: @Sendable (
        ExportFormatKind, String, URL, MarginDatabase, Options
    ) throws -> Report

    public init<P: ExporterProvider>(_ provider: P)
    where P.Options == Options, P.Report == Report {
        self.performExport = { format, studySetID, destinationURL, database, options in
            try provider.export(
                format: format,
                studySetID: studySetID,
                destinationURL: destinationURL,
                database: database,
                options: options
            )
        }
    }

    public init(
        export: @escaping @Sendable (
            ExportFormatKind, String, URL, MarginDatabase, Options
        ) throws -> Report
    ) {
        self.performExport = export
    }

    public func export(
        format: ExportFormatKind,
        studySetID: String,
        destinationURL: URL,
        database: MarginDatabase,
        options: Options
    ) throws -> Report {
        try performExport(format, studySetID, destinationURL, database, options)
    }
}

public extension Notification.Name {
    static let marginProviderRegistryDidChange = Notification.Name("AexusMarginReader.providerRegistryDidChange")
}

/// A newest-first registry. The lock protects registrations, never provider execution.
public final class MarginProviderRegistry<Provider: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var registrations: [(identifier: String, provider: Provider)] = []
    private var registryRevision: UInt64 = 0

    public init() {}

    public var revision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return registryRevision
    }

    public func register(_ provider: Provider, for identifier: String) {
        let displaced: Provider?
        lock.lock()
        if let index = registrations.firstIndex(where: { $0.identifier == identifier }) {
            displaced = registrations.remove(at: index).provider
        } else {
            displaced = nil
        }
        registrations.insert((identifier: identifier, provider: provider), at: 0)
        registryRevision &+= 1
        lock.unlock()
        NotificationCenter.default.post(name: .marginProviderRegistryDidChange, object: self)
        // Provider destruction may reenter the registry, so release replacements outside the lock.
        withExtendedLifetime(displaced) {}
    }

    @discardableResult
    public func unregister(identifier: String) -> Provider? {
        lock.lock()
        guard let index = registrations.firstIndex(where: { $0.identifier == identifier }) else {
            lock.unlock()
            return nil
        }
        let removed = registrations.remove(at: index).provider
        registryRevision &+= 1
        lock.unlock()
        NotificationCenter.default.post(name: .marginProviderRegistryDidChange, object: self)
        return removed
    }

    public func provider(for identifier: String) -> Provider? {
        lock.lock()
        defer { lock.unlock() }
        return registrations.first(where: { $0.identifier == identifier })?.provider
    }

    public func first(where predicate: (Provider) -> Bool) -> Provider? {
        allProviders.first(where: predicate)
    }

    public var allProviders: [Provider] {
        lock.lock()
        defer { lock.unlock() }
        return registrations.map { $0.provider }
    }
}

public enum MarginProviders {
    public static let documentFormats: MarginProviderRegistry<any DocumentFormatProvider> = {
        let registry = MarginProviderRegistry<any DocumentFormatProvider>()
        registry.register(DefaultDocumentFormatProvider(), for: "builtin")
        registry.register(UniversalDocumentFormatProvider(), for: "builtin.universal")
        return registry
    }()

    public static let reviewSchedulers = MarginProviderRegistry<any ReviewSchedulerProvider>()
    public static let mindMapLayouts = MarginProviderRegistry<any MindMapLayoutStrategy>()
}
