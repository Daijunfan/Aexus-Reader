import CryptoKit
import Foundation

public extension NotebookVersionStore {
    /// Re-identify the prepared copy's catalog before its live graph is renamed and imported.
    /// Opaque media, drawings and Xmind resources keep their immutable bytes and object identities.
    func remapForLibraryMerge(identities: LibraryMergeIdentities, activeRoot: URL) throws {
        let clone = URL(fileURLWithPath: db.databasePath)
        try MarginWholeLibraryBackup.validatePreparedForMerge(databaseAt: clone)
        var relationship = FileManager.URLRelationship.other
        try FileManager.default.getRelationship(&relationship, ofDirectoryAt: activeRoot, toItemAt: clone.deletingLastPathComponent())
        guard relationship == .contains else { throw NotebookVersionError.wrongOwner }

        let receipt = "library.backup.history-merge-namespace-v1"
        try db.withVersionCatalogWrite {
            if let previous = db.getSetting(forKey: receipt) {
                guard previous == identities.namespace.uuidString else { throw NotebookVersionError.wrongOwner }
                return
            }
            let catalog = try list()
            guard !catalog.isEmpty else { return }
            let oldIDs = Set(catalog.map(\.id)), newIDs = Set(catalog.map { identities.id($0.id, as: .version) })
            guard newIDs.count == catalog.count, oldIDs.isDisjoint(with: newIDs) else { throw NotebookVersionError.invalidArchive }

            // These are connection-local indexes. Their size is proportional to distinct references, independent
            // of binary byte size. Only one typed record or one 1 MiB binary block is held during verification.
            try db.executeRaw("""
                CREATE TEMP TABLE aexus_merge_version_sizes(hash TEXT PRIMARY KEY, size INTEGER NOT NULL) WITHOUT ROWID;
                CREATE TEMP TABLE aexus_merge_version_records(old_name TEXT NOT NULL, old_hash TEXT NOT NULL, new_name TEXT NOT NULL, new_hash TEXT NOT NULL,
                                                            PRIMARY KEY(old_name,old_hash)) WITHOUT ROWID;
                """)
            defer { try? db.executeRaw("DROP TABLE temp.aexus_merge_version_records; DROP TABLE temp.aexus_merge_version_sizes;") }

            func cachedSize(_ hash: String) throws -> Int64? {
                try db.queryTextRows("SELECT size FROM temp.aexus_merge_version_sizes WHERE hash=?", [hash]).first.flatMap { Int64($0[0]) }
            }
            func remember(_ hash: String, size: Int64) throws {
                _ = try db.queryTextRows("INSERT INTO temp.aexus_merge_version_sizes(hash,size) VALUES(?,?)", [hash,String(size)])
            }
            func checkedSize(_ hash: String) throws -> Int64 {
                if let size = try cachedSize(hash) { return size }
                var verifier = SHA256()
                let size = try db.readNotebookVersionObject(hash) { bytes in
                    try Task.checkCancellation()
                    verifier.update(bufferPointer: bytes)
                }
                let actual = verifier.finalize().map { String(format: "%02x", $0) }.joined()
                guard actual == hash else { throw NotebookVersionError.invalidArchive }
                try remember(hash, size: size)
                return size
            }
            func transform(_ name: String, _ hash: String) throws -> (name: String, hash: String) {
                if let row = try db.queryTextRows("SELECT new_name,new_hash FROM temp.aexus_merge_version_records WHERE old_name=? AND old_hash=?",
                                                  [name,hash]).first { return (row[0],row[1]) }
                let result: (name: String, hash: String)
                if name.hasPrefix("xmind-image/") || name.hasPrefix("xmind-resource/") {
                    _ = try checkedSize(hash)
                    result = (try MarginLibraryMergeGraph.versionRecordName(name, identities: identities), hash)
                } else {
                    guard let prior = try db.notebookVersionObject(hash) else { throw NotebookVersionError.invalidArchive }
                    if try cachedSize(hash) == nil {
                        guard notebookObjectHash(prior) == hash else { throw NotebookVersionError.invalidArchive }
                        try remember(hash, size: Int64(prior.count))
                    }
                    let next = try MarginLibraryMergeGraph.versionRecord(name: name, data: prior, identities: identities, in: db)
                    if prior == next.data {
                        result = (next.name, hash)
                    } else {
                        let changed = notebookObjectHash(next.data)
                        if try cachedSize(changed) == nil {
                            // A matching existing object must verify independently, even when its bytes have no outgoing reference yet.
                            if try !db.queryTextRows("SELECT 1 FROM notebook_version_objects WHERE hash=?", [changed]).isEmpty {
                                _ = try checkedSize(changed)
                            } else {
                                try db.insertNotebookVersionObject(next.data, hash: changed)
                                try remember(changed, size: Int64(next.data.count))
                            }
                        }
                        result = (next.name, changed)
                    }
                }
                _ = try db.queryTextRows("INSERT INTO temp.aexus_merge_version_records(old_name,old_hash,new_name,new_hash) VALUES(?,?,?,?)",
                                         [name,hash,result.name,result.hash])
                return result
            }

            for info in catalog.reversed() {
                try Task.checkCancellation()
                let previous = try references(info)
                let owner = MarginLibraryMergeGraph.versionOwner(info.owner, identities: identities)
                var records = [String:String](), assets = [String:VersionAsset](), sizes = [String:Int64]()
                var logical: Int64 = 0
                for (oldName,hash) in previous.records {
                    let next = try transform(oldName,hash)
                    guard records.updateValue(next.hash, forKey: next.name) == nil else { throw NotebookVersionError.invalidArchive }
                    sizes[hash] = try checkedSize(hash)
                    let size = try checkedSize(next.hash)
                    guard logical <= Int64.max - size else { throw NotebookVersionError.invalidArchive }
                    sizes[next.hash] = size
                    logical += size
                }
                for (oldName,asset) in previous.assets {
                    let name = try MarginLibraryMergeGraph.versionAssetRole(oldName, identities: identities)
                    guard assets.updateValue(asset, forKey: name) == nil else { throw NotebookVersionError.invalidArchive }
                    let size = try checkedSize(asset.hash)
                    guard logical <= Int64.max - size else { throw NotebookVersionError.invalidArchive }
                    sizes[asset.hash] = size
                    logical += size
                }
                try verifyEntry(previous, owner: info.owner, sizes: sizes)
                let content = VersionContent(owner: owner, title: info.title, records: records, assets: assets,
                                             sourceRevisionSHA256: info.sourceRevisionSHA256)
                let newInfo = NotebookVersionInfo(id: identities.id(info.id, as: .version), owner: owner, title: info.title,
                                                  createdAt: info.createdAt, reason: info.reason, label: info.label, digest: try content.digest(),
                                                  recordCount: records.count, assetCount: assets.count, logicalBytes: logical,
                                                  sourceRevisionSHA256: info.sourceRevisionSHA256)
                try insertEntry(.init(info: newInfo, records: records, assets: assets))
                _ = try db.queryTextRows("DELETE FROM notebook_versions WHERE id=?", [info.id])
            }
            // Only verified objects reached from the rewritten catalog are candidates for removal.
            _ = try db.queryTextRows("""
                DELETE FROM notebook_version_objects WHERE hash IN (SELECT hash FROM temp.aexus_merge_version_sizes)
                  AND NOT EXISTS(SELECT 1 FROM notebook_version_refs r WHERE r.hash=notebook_version_objects.hash)
                """)
            try db.setSettingChecked(identities.namespace.uuidString, forKey: receipt)
        }
    }
}
