import Foundation
import MarginCore

/// Strongly typed bridge to the existing exporters; no options are erased to JSON.
public struct BuiltinExporterProvider: ExporterProvider {
    public init() {}

    public func export(
        format: ExportFormatKind,
        studySetID: String,
        destinationURL: URL,
        database: MarginDatabase,
        options: ExportRequestOptions
    ) throws -> ExportExecutionReport {
        try ExportCoordinator.exportBuiltinWithReport(
            format: format,
            studySetID: studySetID,
            destinationURL: destinationURL,
            database: database,
            options: options
        )
    }
}
