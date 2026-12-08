import Foundation

/// A cheap source identity for event-driven cache and native-document refresh.
/// Read on a worker task, before loading source bytes, and verify again afterwards.
/// It intentionally avoids hashing the whole file or doing filesystem work per frame.
enum ReaderDocumentSourceRevision: Equatable, Sendable {
    case missing
    case present(size: UInt64, modificationTime: Double, inode: UInt64, device: UInt64)

    static func read(filePath: String) -> Self {
        let sourceURL = URL(fileURLWithPath: filePath).resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: sourceURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let modificationDate = attributes[.modificationDate] as? Date,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let device = attributes[.systemNumber] as? NSNumber else {
            return .missing
        }
        return .present(
            size: size.uint64Value,
            modificationTime: modificationDate.timeIntervalSinceReferenceDate,
            inode: inode.uint64Value,
            device: device.uint64Value
        )
    }
}
