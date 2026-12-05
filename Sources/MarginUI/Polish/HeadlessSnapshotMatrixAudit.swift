import Foundation
import ImageIO
import MarginCore

public struct HeadlessSnapshotMatrixAuditReport: Codable, Sendable {
    public let passed: Bool
    public let directory: String
    public let expectedCaptureCount: Int
    public let validatedCaptureCount: Int
    public let missingCaptures: [String]
    public let duplicateCaptures: [String]
    public let issues: [String]
    public let uncapturedNativeSurfaces: [String]
    public let scope: String
}

/// Validates files emitted by the production snapshot engine. This deliberately
/// does not turn an unsupported system presentation into a claimed screenshot.
public enum HeadlessSnapshotMatrixAudit {
    public static func validate(
        directoryURL: URL,
        scenes: [HeadlessSnapshotScene] = HeadlessSnapshotScene.allCases,
        themes: [ThemePreset] = ThemePreset.allCases,
        minimumScale: Double = 2
    ) throws -> HeadlessSnapshotMatrixAuditReport {
        guard minimumScale.isFinite, minimumScale >= 1 else {
            throw NSError(domain: "HeadlessSnapshotMatrixAudit", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "minimumScale must be finite and at least 1."])
        }
        let fm = FileManager.default
        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: directoryURL, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles], errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw NSError(domain: "HeadlessSnapshotMatrixAudit", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot enumerate snapshot directory."])
        }
        let files = enumerator.compactMap { $0 as? URL }
            .filter { $0.lastPathComponent.hasSuffix(".bounds.json") }
            .sorted { $0.path < $1.path }
        if let enumerationError { throw enumerationError }
        let expected = Set(scenes.flatMap { scene in themes.map { "\(scene.rawValue)__\($0.rawValue)" } })
        var seen = Set<String>()
        var duplicates = Set<String>()
        var issues: [String] = []
        var validated = 0

        for file in files {
            do {
                try autoreleasepool {
                    let report = try JSONDecoder().decode(HeadlessSnapshotItemReport.self, from: Data(contentsOf: file))
                    let key = "\(report.scene)__\(report.theme)"
                    guard expected.contains(key) else { return }
                    if !seen.insert(key).inserted {
                        duplicates.insert(key)
                        return
                    }
                    var captureIssues = report.issues
                    if let scene = HeadlessSnapshotScene(rawValue: report.scene) {
                        captureIssues.append(contentsOf: routeIssues(for: scene, report: report))
                    }
                    if !report.scaleFactor.isFinite || report.scaleFactor < minimumScale {
                        captureIssues.append("Scale \(report.scaleFactor) is below \(minimumScale)x.")
                    }
                    if report.pointWidth <= 0 || report.pointHeight <= 0
                        || report.pixelWidth <= 0 || report.pixelHeight <= 0 {
                        captureIssues.append("Non-positive image or viewport dimensions.")
                    } else if report.scaleFactor.isFinite {
                        let expectedWidth = Double(report.pointWidth) * report.scaleFactor
                        let expectedHeight = Double(report.pointHeight) * report.scaleFactor
                        if abs(Double(report.pixelWidth) - expectedWidth) > 1
                            || abs(Double(report.pixelHeight) - expectedHeight) > 1 {
                            captureIssues.append("Point dimensions and Retina pixel dimensions disagree.")
                        }
                    }
                    if !report.nonUniformPixelRatio.isFinite || report.nonUniformPixelRatio <= 0.005 {
                        captureIssues.append("Capture is blank or nearly uniform.")
                    }
                    if let scene = HeadlessSnapshotScene(rawValue: report.scene),
                       let expectedArrangement = scene.expectedPaneArrangement {
                        if report.paneArrangement != expectedArrangement {
                            captureIssues.append("Missing or incorrect measured split arrangement.")
                        }
                        let seam = expectedArrangement == "stacked" ? report.leftDeltaPt : report.topDeltaPt
                        if let seam, seam.isFinite {
                            if abs(seam) > 0.5 { captureIssues.append("Split seam exceeds 0.5pt: \(seam).") }
                        } else {
                            captureIssues.append("Missing finite split-seam measurement.")
                        }
                    }
                    if report.elements.contains(where: {
                        ![$0.x, $0.y, $0.width, $0.height].allSatisfy(\.isFinite)
                            || $0.width < 0 || $0.height < 0
                    }) {
                        captureIssues.append("Invalid element bounds.")
                    }
                    let imageAtRecordedPath = URL(fileURLWithPath: report.imagePath)
                    let imageURL = fm.fileExists(atPath: imageAtRecordedPath.path)
                        ? imageAtRecordedPath : file.deletingLastPathComponent().appendingPathComponent(imageAtRecordedPath.lastPathComponent)
                    guard let imageSource = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
                          let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
                          let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                          let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                          CGImageSourceGetStatus(imageSource) == .statusComplete else {
                        issues.append("\(key): PNG is absent, incomplete, or unreadable.")
                        return
                    }
                    if width != report.pixelWidth || height != report.pixelHeight {
                        captureIssues.append("PNG dimensions \(width)x\(height) differ from bounds metadata.")
                    }
                    if captureIssues.isEmpty {
                        validated += 1
                    } else {
                        issues.append(contentsOf: captureIssues.map { "\(key): \($0)" })
                    }
                }
            } catch {
                issues.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let missing = expected.subtracting(seen).sorted()
        let native = HeadlessSnapshotCatalog.entries
            .filter { $0.availability != "renderable" }.map(\.scene).sorted()
        return HeadlessSnapshotMatrixAuditReport(
            passed: !expected.isEmpty && missing.isEmpty && duplicates.isEmpty && issues.isEmpty,
            directory: directoryURL.path,
            expectedCaptureCount: expected.count,
            validatedCaptureCount: validated,
            missingCaptures: missing,
            duplicateCaptures: duplicates.sorted(),
            issues: issues,
            uncapturedNativeSurfaces: native,
            scope: "Production PNG dimensions, scale, recorded geometry, split alignment, observed library/document/review routes, capture issues and complete requested scene/theme coverage. Visual similarity requires human image inspection. Native system menu/window chrome listed as uncaptured is excluded, never counted as a pass."
        )
    }

    /// A visually plausible image cannot substitute for mounting the requested route.
    /// Older reports still decode, but missing route evidence cannot pass this gate.
    private static func routeIssues(
        for scene: HeadlessSnapshotScene,
        report: HeadlessSnapshotItemReport
    ) -> [String] {
        var issues: [String] = []
        if scene.isDocumentReaderScene {
            if case let .documentReader(documentID)? = report.activeRoute {
                if documentID.isEmpty || report.activeDocumentID != documentID {
                    issues.append("Document route and mounted document identity disagree.")
                }
            } else {
                issues.append("Missing observed independent document-reader route.")
            }
            if report.activeReviewDeckID != nil {
                issues.append("Document-reader capture retains an active review deck.")
            }
        } else if scene.isReviewDeckScene {
            if case let .reviewDeck(deckID)? = report.activeRoute {
                if deckID.isEmpty || report.activeReviewDeckID != deckID {
                    issues.append("Review route and mounted deck identity disagree.")
                }
            } else {
                issues.append("Missing observed independent review-deck route.")
            }
        } else if scene.isLibraryScene {
            if case .library? = report.activeRoute {
                // The specific library section is recorded by ActiveWorkspaceRoute.
            } else {
                issues.append("Missing observed library route.")
            }
            if report.activeReviewDeckID != nil {
                issues.append("Library capture retains an active review deck.")
            }
        }
        if (scene.isLibraryScene || scene.isDocumentReaderScene || scene.isReviewDeckScene)
            && report.isMindMapVisible != false {
            issues.append("Non-study capture must record isMindMapVisible=false.")
        }
        return issues
    }
}
