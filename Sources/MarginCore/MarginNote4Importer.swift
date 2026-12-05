import Foundation
import PDFKit
import SQLite3

/// Lossless read-only SQLite importer for genuine MarginNote 4 `.marginnotes` files & directory bundles
/// (`ZTOPIC`, `ZBOOKCONFIG`, `ZBOOKNOTE`, `ZMEDIA`).
public enum MarginNote4Importer {

    public static func isSQLiteDatabaseFile(_ fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        try? handle.close()
        guard let str = String(data: header, encoding: .ascii) else { return false }
        return str.hasPrefix("SQLite format 3")
    }

    public static func resolveSQLiteFileURL(from inputURL: URL) -> URL? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDir) else {
            return nil
        }
        if !isDir.boolValue {
            return isSQLiteDatabaseFile(inputURL) ? inputURL : nil
        }
        guard let enumerator = FileManager.default.enumerator(
            at: inputURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var fallbackCandidate: URL? = nil
        for case let fileURL as URL in enumerator {
            var childDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &childDir), !childDir.boolValue else {
                continue
            }
            let ext = fileURL.pathExtension.lowercased()
            let name = fileURL.lastPathComponent.lowercased()
            if let handle = try? FileHandle(forReadingFrom: fileURL) {
                let header = (try? handle.read(upToCount: 16)) ?? Data()
                try? handle.close()
                if let str = String(data: header, encoding: .ascii), str.hasPrefix("SQLite format 3") {
                    if ext == "marginnotes" || ext == "mn4" || ext == "sqlite" || ext == "db" || name.contains("persistentstore") {
                        return fileURL
                    }
                    if fallbackCandidate == nil {
                        fallbackCandidate = fileURL
                    }
                }
            }
        }
        return fallbackCandidate
    }

    public static func importMarginNotesFile(from url: URL, into database: MarginDatabase) throws -> StudySet {
        guard let sqliteURL = resolveSQLiteFileURL(from: url) else {
            throw MarginDatabaseError.openFailed("Cannot locate SQLite database inside .marginnotes at \(url.path)")
        }

        var srcDB: OpaquePointer?
        guard sqlite3_open_v2(sqliteURL.path, &srcDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let srcDB else {
            let msg = srcDB.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let srcDB { sqlite3_close(srcDB) }
            throw MarginDatabaseError.openFailed("Cannot open .marginnotes SQLite file at \(sqliteURL.path): \(msg)")
        }
        defer { sqlite3_close_v2(srcDB) }

        // Keep ID preflight and the subsequent note read on the same source snapshot.
        guard sqlite3_exec(srcDB, "BEGIN", nil, nil, nil) == SQLITE_OK else {
            throw MarginDatabaseError.openFailed(String(cString: sqlite3_errmsg(srcDB)))
        }

        var qcStmt: OpaquePointer?
        var integrityOK = false
        if sqlite3_prepare_v2(srcDB, "PRAGMA quick_check(1);", -1, &qcStmt, nil) == SQLITE_OK,
           sqlite3_step(qcStmt) == SQLITE_ROW {
            integrityOK = colText(qcStmt, 0).lowercased() == "ok"
        }
        sqlite3_finalize(qcStmt)
        guard integrityOK else {
            throw MarginDatabaseError.openFailed("Corrupted .marginnotes SQLite pages at \(sqliteURL.path)")
        }

        var schemaStmt: OpaquePointer?
        var hasMarginNoteTables = false
        if sqlite3_prepare_v2(
            srcDB,
            "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('ZTOPIC', 'ZBOOKNOTE');",
            -1,
            &schemaStmt,
            nil
        ) == SQLITE_OK, sqlite3_step(schemaStmt) == SQLITE_ROW {
            hasMarginNoteTables = sqlite3_column_int(schemaStmt, 0) > 0
        }
        sqlite3_finalize(schemaStmt)
        guard hasMarginNoteTables else {
            throw MarginDatabaseError.openFailed("Invalid or corrupted .marginnotes schema at \(sqliteURL.path)")
        }

        let bookNoteColumns = tableColumnNames(in: srcDB, table: "ZBOOKNOTE")
        if bookNoteColumns.contains("ZNOTEID") {
            try validateUniqueNoteIDs(in: srcDB)
        }
        let mediaDir = database.mediaDirectoryURL
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        // 1. Extract ZMEDIA image/handwriting/audio blobs (supports raw binary & NSKeyedArchiver bplist00)
        struct ExtractedMN4Media {
            let path: String
            let ext: String
            let isImage: Bool
            let isAudio: Bool
        }
        let zmediaColumns = tableColumnNames(in: srcDB, table: "ZMEDIA")
        let hasZMediaThumbnail = zmediaColumns.contains("ZTHUMBNAIL")
        let mediaSQL = hasZMediaThumbnail
            ? "SELECT ZMD5, ZDATA, ZTHUMBNAIL FROM ZMEDIA WHERE ZMD5 IS NOT NULL;"
            : "SELECT ZMD5, ZDATA FROM ZMEDIA WHERE ZMD5 IS NOT NULL AND ZDATA IS NOT NULL;"
        var mediaByMD5: [String: ExtractedMN4Media] = [:]
        var mediaStmt: OpaquePointer?
        if sqlite3_prepare_v2(srcDB, mediaSQL, -1, &mediaStmt, nil) == SQLITE_OK {
            while sqlite3_step(mediaStmt) == SQLITE_ROW {
                let md5 = colText(mediaStmt, 0).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !md5.isEmpty else { continue }
                var candidateBlobs: [Data] = []
                if let primary = colBlob(mediaStmt, 1) {
                    candidateBlobs.append(contentsOf: unwrapMN4ArchivedBlobs(primary))
                }
                if hasZMediaThumbnail, let thumb = colBlob(mediaStmt, 2) {
                    candidateBlobs.append(contentsOf: unwrapMN4ArchivedBlobs(thumb))
                }
                for payload in candidateBlobs {
                    if let detected = detectMN4MediaFormat(payload) {
                        let dest = mediaDir.appendingPathComponent("mn4_\(md5).\(detected.ext)")
                        if !FileManager.default.fileExists(atPath: dest.path) {
                            try? payload.write(to: dest, options: .atomic)
                        }
                        mediaByMD5[md5] = ExtractedMN4Media(
                            path: dest.path,
                            ext: detected.ext,
                            isImage: detected.isImage,
                            isAudio: detected.isAudio
                        )
                        break
                    }
                }
            }
        }
        sqlite3_finalize(mediaStmt)
        let knownMediaMD5s = Set(mediaByMD5.keys)

        // 2. Read primary ZTOPIC (prefer main board with ZBOOKLIST)
        var topicID = UUID().uuidString
        var topicTitle = url.deletingPathExtension().lastPathComponent
        var rawBookList = ""
        var localBookMD5 = ""
        var rawMindLinks = ""
        var topicStmt: OpaquePointer?
        let topicSQL = """
        SELECT ZTOPICID, ZTITLE, ZBOOKLIST, COALESCE(ZLOCALBOOKMD5, ''), COALESCE(ZMINDLINKS, '')
        FROM ZTOPIC
        ORDER BY length(COALESCE(ZBOOKLIST, '')) DESC, Z_PK ASC
        LIMIT 1;
        """
        if sqlite3_prepare_v2(srcDB, topicSQL, -1, &topicStmt, nil) == SQLITE_OK,
           sqlite3_step(topicStmt) == SQLITE_ROW {
            let tid = colText(topicStmt, 0)
            let tt = colText(topicStmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            rawBookList = colText(topicStmt, 2)
            localBookMD5 = colText(topicStmt, 3).trimmingCharacters(in: .whitespacesAndNewlines)
            rawMindLinks = colText(topicStmt, 4).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tid.isEmpty { topicID = tid }
            if !tt.isEmpty { topicTitle = tt }
        }
        sqlite3_finalize(topicStmt)

        let studySetID = UUID().uuidString

        // 3. Reconstruct MarginDocument entries from ZBOOKCONFIG (with fresh non-colliding or deterministic IDs)
        var docByMD5: [String: MarginDocument] = [:]
        let searchDirs: [URL] = [
            url,
            url.deletingLastPathComponent(),
            sqliteURL.deletingLastPathComponent()
        ]

        var bookStmt: OpaquePointer?
        if sqlite3_prepare_v2(srcDB, "SELECT ZMD5LONG, ZMD5, ZTITLE, ZCURRPAGE FROM ZBOOKCONFIG;", -1, &bookStmt, nil) == SQLITE_OK {
            while sqlite3_step(bookStmt) == SQLITE_ROW {
                let md5Long = colText(bookStmt, 0)
                let md5Short = colText(bookStmt, 1)
                let key = !md5Long.isEmpty ? md5Long : md5Short
                guard !key.isEmpty else { continue }
                let rawTitle = colText(bookStmt, 2)
                let currPage = max(0, Int(sqlite3_column_int(bookStmt, 3)) - 1)
                let cleanTitle = rawTitle.isEmpty ? "导入文献_\(key.prefix(6))" : (rawTitle as NSString).deletingPathExtension

                var resolvedPath = sqliteURL.deletingLastPathComponent().appendingPathComponent("\(cleanTitle).pdf").path
                var pageCount = 1
                for dir in searchDirs {
                    if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                        if let match = items.first(where: {
                            $0.pathExtension.lowercased() == "pdf" &&
                            ($0.deletingPathExtension().lastPathComponent == cleanTitle || rawTitle.contains($0.deletingPathExtension().lastPathComponent))
                        }) {
                            resolvedPath = match.path
                            if let pdf = PDFDocument(url: match) {
                                pageCount = max(1, pdf.pageCount)
                            }
                            break
                        }
                    }
                }

                let existingDoc = database.getDocument(id: key)
                let doc: MarginDocument
                if let existingDoc {
                    doc = existingDoc
                } else {
                    var storedPath = resolvedPath
                    var recordedOriginalPath: String? = nil
                    let fm = FileManager.default
                    if fm.fileExists(atPath: resolvedPath), !database.isPathInsideManagedStorage(resolvedPath) {
                        let sourceURL = URL(fileURLWithPath: resolvedPath).standardizedFileURL
                        let resolvedSourceURL = sourceURL.resolvingSymlinksInPath()
                        let safeDirName = key.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
                        let managedDocDir = database.managedDocumentsDirectory.appendingPathComponent(safeDirName, isDirectory: true)
                        let sanitizedFile = sourceURL.lastPathComponent.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
                        let destURL = managedDocDir.appendingPathComponent(sanitizedFile.isEmpty ? "\(cleanTitle).pdf" : sanitizedFile)
                        try? fm.createDirectory(at: managedDocDir, withIntermediateDirectories: true)
                        if fm.fileExists(atPath: destURL.path) {
                            try? fm.removeItem(at: destURL)
                        }
                        if (try? fm.copyItem(at: resolvedSourceURL, to: destURL)) != nil {
                            storedPath = destURL.path
                            recordedOriginalPath = sourceURL.path
                        }
                    }
                    doc = MarginDocument(
                        id: key,
                        title: cleanTitle,
                        filePath: storedPath,
                        format: .pdf,
                        pageCount: pageCount,
                        currentPage: currPage,
                        originalFilePath: recordedOriginalPath
                    )
                }
                docByMD5[key] = doc
                if !md5Short.isEmpty { docByMD5[md5Short] = doc }
            }
        }
        sqlite3_finalize(bookStmt)

        // 4. Read ZBOOKNOTE records (safely checking optional ZHIGHLIGHT_PIC / ZNOTES columns)
        struct RawMNNote {
            let noteID: String
            let noteTopicID: String
            let groupNoteID: String
            let bookMD5: String
            let startPage: Int?
            let title: String
            let highlightText: String
            let notesText: String
            let highlightStyle: String
            let startPos: String
            let endPos: String
            let mindLinks: [String]
            let childMapNoteID: String?
            let isClosed: Bool
            let mindPos: String
            let mediaHashes: [String]
            let highlightPicHashes: [String]
            let notesArchiveHashes: [String]
        }

        let selectHighlightPicExpr = bookNoteColumns.contains("ZHIGHLIGHT_PIC") ? "ZHIGHLIGHT_PIC" : "NULL"
        let selectNotesBlobExpr = bookNoteColumns.contains("ZNOTES") ? "ZNOTES" : "NULL"
        let selectGroupExpr = bookNoteColumns.contains("ZGROUPNOTEID") ? "COALESCE(ZGROUPNOTEID, '')" : "''"

        var allFetchedNotes: [RawMNNote] = []
        let noteSQL = """
        SELECT ZNOTEID, ZTOPICID, ZBOOKMD5, ZSTARTPAGE, ZNOTETITLE, ZHIGHLIGHT_TEXT,
               ZNOTES_TEXT, ZHIGHLIGHT_STYLE, ZSTARTPOS, ZENDPOS, ZMINDLINKS,
               ZCHILDMAPNOTEID, ZMINDCLOSE, ZMINDPOS, ZMEDIA_LIST,
               \(selectHighlightPicExpr), \(selectNotesBlobExpr), \(selectGroupExpr)
        FROM ZBOOKNOTE
        WHERE ZNOTEID IS NOT NULL AND ZNOTEID != '';
        """
        var noteStmt: OpaquePointer?
        if sqlite3_prepare_v2(srcDB, noteSQL, -1, &noteStmt, nil) == SQLITE_OK {
            while sqlite3_step(noteStmt) == SQLITE_ROW {
                let nid = colText(noteStmt, 0)
                let ntid = colText(noteStmt, 1)
                let bmd5 = colText(noteStmt, 2)
                let sp: Int? = {
                    guard sqlite3_column_type(noteStmt, 3) != SQLITE_NULL else { return nil }
                    let raw = Int(sqlite3_column_int(noteStmt, 3))
                    let clean = raw >= 0x10000 ? (raw & 0xFF) : raw
                    return max(0, clean - 1)
                }()
                let nTitle = colText(noteStmt, 4)
                let hlText = colText(noteStmt, 5)
                let notesText = colText(noteStmt, 6)
                let styleStr = colText(noteStmt, 7)
                let sPos = colText(noteStmt, 8)
                let ePos = colText(noteStmt, 9)
                let mLinks = colText(noteStmt, 10).split(separator: "|").map(String.init).filter { !$0.isEmpty }
                let childMap = colText(noteStmt, 11)
                let closed = sqlite3_column_int(noteStmt, 12) != 0
                let posStr = colText(noteStmt, 13)
                let medias = colText(noteStmt, 14)
                    .split(whereSeparator: { $0 == "-" || $0 == "|" || $0 == "," })
                    .map(String.init)
                    .filter { !$0.isEmpty }
                let hPicHashes = extractMD5ReferencesFromMN4Blob(colBlob(noteStmt, 15), knownMediaKeys: knownMediaMD5s)
                let zNotesHashes = extractMD5ReferencesFromMN4Blob(colBlob(noteStmt, 16), knownMediaKeys: knownMediaMD5s)
                let groupID = colText(noteStmt, 17).trimmingCharacters(in: .whitespacesAndNewlines)

                allFetchedNotes.append(RawMNNote(
                    noteID: nid,
                    noteTopicID: ntid,
                    groupNoteID: groupID,
                    bookMD5: bmd5,
                    startPage: sp,
                    title: nTitle,
                    highlightText: hlText,
                    notesText: notesText,
                    highlightStyle: styleStr,
                    startPos: sPos,
                    endPos: ePos,
                    mindLinks: mLinks,
                    childMapNoteID: childMap.isEmpty ? nil : childMap,
                    isClosed: closed,
                    mindPos: posStr,
                    mediaHashes: medias,
                    highlightPicHashes: hPicHashes,
                    notesArchiveHashes: zNotesHashes
                ))
            }
        }
        sqlite3_finalize(noteStmt)
        guard sqlite3_exec(srcDB, "COMMIT", nil, nil, nil) == SQLITE_OK else {
            throw MarginDatabaseError.stepFailed(String(cString: sqlite3_errmsg(srcDB)))
        }

        let referencedChildIDs = Set(allFetchedNotes.flatMap(\.mindLinks))
        var groupedChildrenByOwner: [String: [RawMNNote]] = [:]
        var rawNotes: [RawMNNote] = []
        for item in allFetchedNotes {
            if !item.groupNoteID.isEmpty && !referencedChildIDs.contains(item.noteID) {
                groupedChildrenByOwner[item.groupNoteID, default: []].append(item)
                continue
            }
            let hasContent = !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !item.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !item.notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !item.mindLinks.isEmpty
                || item.childMapNoteID != nil
                || !item.mediaHashes.isEmpty
                || !item.highlightPicHashes.isEmpty
                || !item.notesArchiveHashes.isEmpty
                || referencedChildIDs.contains(item.noteID)
            if hasContent {
                rawNotes.append(item)
            }
        }

        // Reconstruct parent links & remap note IDs to fresh UUIDs so repeated imports never collide
        var parentByChild: [String: (parentID: String, sortIndex: Int)] = [:]
        var ownerBySubTopicID: [String: String] = [:]
        var idRemap: [String: String] = [:]
        for rn in rawNotes {
            idRemap[rn.noteID] = UUID().uuidString
            if let cm = rn.childMapNoteID, !cm.isEmpty {
                ownerBySubTopicID[cm] = rn.noteID
            }
        }
        for rn in rawNotes {
            for (idx, cid) in rn.mindLinks.enumerated() {
                parentByChild[cid] = (rn.noteID, idx)
            }
        }

        var builtExcerpts: [Excerpt] = []
        var builtNodes: [MindMapNode] = []

        for (idx, rn) in rawNotes.enumerated() {
            guard let newNodeID = idRemap[rn.noteID] else { continue }
            let colorIdx = parseMNColorIndex(rn.highlightStyle)
            let docID: String? = {
                guard !rn.bookMD5.isEmpty else { return nil }
                if let existing = docByMD5[rn.bookMD5] { return existing.id }
                let placeholder = MarginDocument(
                    id: rn.bookMD5,
                    title: "关联文档 \(rn.bookMD5.prefix(6))",
                    filePath: "",
                    format: .pdf
                )
                docByMD5[rn.bookMD5] = placeholder
                return placeholder.id
            }()

            var orderedMediaHashes: [String] = []
            for h in (rn.highlightPicHashes + rn.mediaHashes + rn.notesArchiveHashes) where !orderedMediaHashes.contains(h) {
                orderedMediaHashes.append(h)
            }
            let noteImagePaths = orderedMediaHashes.compactMap { h -> String? in
                guard let m = mediaByMD5[h], m.isImage else { return nil }
                return m.path
            }
            let noteAudioPaths = orderedMediaHashes.compactMap { h -> String? in
                guard let m = mediaByMD5[h], m.isAudio else { return nil }
                return m.path
            }
            let firstImagePath = noteImagePaths.first
            let parsedRect = parseMNHighlightRect(startPos: rn.startPos, endPos: rn.endPos)

            var excerptID: String? = nil
            if let docID, (!rn.highlightText.isEmpty || firstImagePath != nil) {
                let ex = Excerpt(
                    id: UUID().uuidString,
                    studySetID: studySetID,
                    documentID: docID,
                    pageIndex: rn.startPage ?? 0,
                    kind: (!rn.highlightText.isEmpty) ? .text : .rectImage,
                    text: rn.highlightText,
                    imagePath: firstImagePath,
                    rects: parsedRect.map { [$0] } ?? [],
                    colorIndex: colorIdx,
                    linkedNodeID: newNodeID
                )
                builtExcerpts.append(ex)
                excerptID = ex.id
            }

            var comments: [CommentBlock] = []
            let cleanNotes = rn.notesText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanNotes.isEmpty {
                comments.append(CommentBlock(kind: .markdown, content: cleanNotes))
            }
            for extraImagePath in noteImagePaths.dropFirst() {
                comments.append(CommentBlock(kind: .image, content: "", imagePath: extraImagePath))
            }
            for audioPath in noteAudioPaths {
                let audioFilename = URL(fileURLWithPath: audioPath).lastPathComponent
                comments.append(CommentBlock(kind: .markdown, content: "🔊 录音媒体：\(audioFilename)", imagePath: audioPath))
            }

            let isMainOrSubMindMapCard: Bool = {
                if rn.noteTopicID.isEmpty || rn.noteTopicID == topicID { return true }
                if ownerBySubTopicID[rn.noteTopicID] != nil { return true }
                if parentByChild[rn.noteID] != nil || !rn.mindLinks.isEmpty { return true }
                return false
            }()
            if !isMainOrSubMindMapCard {
                if let exIdx = builtExcerpts.indices.last, builtExcerpts[exIdx].linkedNodeID == newNodeID {
                    builtExcerpts[exIdx].linkedNodeID = nil
                }
                continue
            }

            let mappedParent = parentByChild[rn.noteID].flatMap { idRemap[$0.parentID] }
            let mappedOwner: String? = {
                guard rn.noteTopicID != topicID, !rn.noteTopicID.isEmpty else { return nil }
                if let oldOwner = ownerBySubTopicID[rn.noteTopicID] {
                    return idRemap[oldOwner]
                }
                return nil
            }()

            let (posX, posY) = parseMNMindPos(rn.mindPos, fallbackIndex: idx)
            let resolvedTitle: String = {
                let t = rn.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
                let h = rn.highlightText.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\n", with: " ")
                if !h.isEmpty { return String(h.prefix(40)) }
                let c = cleanNotes.replacingOccurrences(of: "\n", with: " ")
                if !c.isEmpty { return String(c.prefix(40)) }
                if firstImagePath != nil {
                    if let sp = rn.startPage { return "插图摘录 · P.\(sp + 1)" }
                    return "插图摘录"
                }
                if let sp = rn.startPage { return "页码批注 · P.\(sp + 1)" }
                return "笔记卡片"
            }()

            var mergedExcerptIDs: [String] = []
            var combinedBody = rn.highlightText.trimmingCharacters(in: .whitespacesAndNewlines)
            for grouped in groupedChildrenByOwner[rn.noteID] ?? [] {
                let gText = grouped.highlightText.trimmingCharacters(in: .whitespacesAndNewlines)
                let gNote = grouped.notesText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !gText.isEmpty {
                    combinedBody = combinedBody.isEmpty ? gText : (combinedBody + "\n\n" + gText)
                    if let gDocID = (!grouped.bookMD5.isEmpty ? docByMD5[grouped.bookMD5]?.id : docID) {
                        let gRect = parseMNHighlightRect(startPos: grouped.startPos, endPos: grouped.endPos)
                        let gEx = Excerpt(
                            id: UUID().uuidString,
                            studySetID: studySetID,
                            documentID: gDocID,
                            pageIndex: grouped.startPage ?? 0,
                            kind: .text,
                            text: gText,
                            rects: gRect.map { [$0] } ?? [],
                            colorIndex: colorIdx,
                            linkedNodeID: newNodeID
                        )
                        builtExcerpts.append(gEx)
                        mergedExcerptIDs.append(gEx.id)
                    }
                }
                if !gNote.isEmpty {
                    comments.append(CommentBlock(kind: .markdown, content: gNote))
                }
            }

            let isPureTitle = combinedBody.isEmpty && comments.isEmpty && firstImagePath == nil
            let estWidth: Double = isPureTitle
                ? min(232.0, max(136.0, Double(resolvedTitle.count) * 13.5 + 34.0))
                : 246.0
            let bodyLines = max(1, (combinedBody.count + 17) / 18)
            let estHeight: Double = isPureTitle
                ? 40.0
                : min(220.0, max(78.0, 36.0 + Double(bodyLines) * 18.0 + Double(comments.count) * 26.0 + (firstImagePath != nil ? 96.0 : 0.0)))

            let node = MindMapNode(
                id: newNodeID,
                studySetID: studySetID,
                parentID: mappedParent,
                childMindMapOwnerID: mappedOwner,
                hasChildMindMap: rn.childMapNoteID != nil,
                title: resolvedTitle,
                bodyText: combinedBody,
                excerptID: excerptID,
                mergedExcerptIDs: mergedExcerptIDs,
                documentID: docID,
                pageIndex: rn.startPage,
                highlightRect: parsedRect,
                imagePath: firstImagePath,
                comments: comments,
                colorIndex: colorIdx,
                x: posX,
                y: posY,
                width: estWidth,
                height: estHeight,
                isCollapsed: rn.isClosed,
                sortOrder: parentByChild[rn.noteID]?.sortIndex ?? idx
            )
            builtNodes.append(node)
        }

        let topMindLinkOrder: [String: Int] = {
            var order: [String: Int] = [:]
            for (i, rawID) in rawMindLinks.split(separator: "|").map({ String($0).trimmingCharacters(in: .whitespacesAndNewlines) }).enumerated() where !rawID.isEmpty {
                if let mapped = idRemap[rawID], order[mapped] == nil {
                    order[mapped] = i
                }
            }
            return order
        }()
        if !topMindLinkOrder.isEmpty {
            for i in builtNodes.indices where builtNodes[i].parentID == nil && builtNodes[i].childMindMapOwnerID == nil {
                if let explicitOrder = topMindLinkOrder[builtNodes[i].id] {
                    builtNodes[i].sortOrder = explicitOrder
                } else {
                    builtNodes[i].sortOrder += topMindLinkOrder.count + 100
                }
            }
        }

        builtNodes = layoutImportedMindMapTrees(builtNodes, preserveRootSortOrder: !topMindLinkOrder.isEmpty)

        let uniqueDocs = Array(Dictionary(docByMD5.values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values)
        let orderedDocIDs: [String] = {
            var combined: [String] = []
            if !localBookMD5.isEmpty, let primaryID = docByMD5[localBookMD5]?.id {
                combined.append(primaryID)
            }
            for md5 in rawBookList.split(separator: "|").map(String.init) {
                if let did = docByMD5[md5]?.id, !combined.contains(did) {
                    combined.append(did)
                }
            }
            if combined.isEmpty {
                return uniqueDocs.map(\.id)
            }
            for doc in uniqueDocs where !combined.contains(doc.id) {
                combined.append(doc.id)
            }
            return combined
        }()

        let studySet = StudySet(
            id: studySetID,
            title: topicTitle,
            documentIDs: orderedDocIDs,
            activeDocumentID: orderedDocIDs.first
        )

        try database.inTransaction {
            for doc in uniqueDocs {
                try database.upsertDocument(doc)
            }
            try database.upsertStudySet(studySet)
            for ex in builtExcerpts {
                try database.upsertExcerpt(ex)
            }
            for node in builtNodes {
                try database.upsertNode(node)
            }
        }
        return studySet
    }

    /// Maps MarginNote 4's binary 16-color hex index (`0..f`) 1:1 to `MarginTokens.highlightPalette[0..15]`
    private static func parseMNColorIndex(_ style: String) -> Int {
        guard let lastChar = style.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().last,
              let hexVal = Int(String(lastChar), radix: 16),
              (0..<16).contains(hexVal) else {
            return 0
        }
        return hexVal
    }

    private static func layoutImportedMindMapTrees(_ input: [MindMapNode], preserveRootSortOrder: Bool = false) -> [MindMapNode] {
        guard !input.isEmpty else { return input }
        var byID = Dictionary(uniqueKeysWithValues: input.map { ($0.id, $0) })
        let hGap: Double = 58.0
        let vGap: Double = 16.0

        for scopeNodes in Dictionary(grouping: input, by: \.childMindMapOwnerID).values {
            let scopeIDs = Set(scopeNodes.map(\.id))
            var childrenMap: [String: [String]] = [:]
            var roots: [String] = []
            for n in scopeNodes.sorted(by: { $0.sortOrder < $1.sortOrder }) {
                if let pid = n.parentID, scopeIDs.contains(pid) {
                    childrenMap[pid, default: []].append(n.id)
                } else {
                    roots.append(n.id)
                }
            }

            // Each node has at most one parent. Rootless cycles and descendants
            // hidden by a collapsed node keep their imported coordinates.
            var visible = roots
            var next = 0
            while next < visible.count {
                let id = visible[next]
                next += 1
                if byID[id]?.isCollapsed == false, let children = childrenMap[id] {
                    visible.append(contentsOf: children)
                }
            }

            var spans: [String: (height: Double, childrenHeight: Double)] = [:]
            for id in visible.reversed() {
                guard let node = byID[id] else { continue }
                guard !node.isCollapsed, let children = childrenMap[id] else {
                    spans[id] = (max(40.0, node.height), 0)
                    continue
                }
                var sum = 0.0
                for (index, child) in children.enumerated() {
                    if index > 0 { sum += vGap }
                    sum += spans[child]?.height ?? 48.0
                }
                spans[id] = (max(node.height, sum), sum)
            }

            // Sort roots by ZTOPIC.ZMINDLINKS sortOrder when available, else main multi-branch trees first
            let sortedRoots: [String] = preserveRootSortOrder
                ? roots.sorted { (byID[$0]?.sortOrder ?? 0) < (byID[$1]?.sortOrder ?? 0) }
                : roots.sorted { lhs, rhs in
                    let lc = (childrenMap[lhs]?.count ?? 0)
                    let rc = (childrenMap[rhs]?.count ?? 0)
                    if (lc > 0) != (rc > 0) { return lc > rc }
                    return (byID[lhs]?.y ?? 0) < (byID[rhs]?.y ?? 0)
                }

            var currentRootY = 64.0
            var positions: [(id: String, x: Double, topY: Double)] = []
            for root in sortedRoots {
                positions.append((root, 72.0, currentRootY))
                currentRootY += (spans[root]?.height ?? 48.0) + 84.0
            }
            while let position = positions.popLast() {
                guard var node = byID[position.id], let span = spans[position.id] else { continue }
                node.x = position.x
                node.y = position.topY + (span.height - node.height) * 0.5
                byID[position.id] = node
                guard !node.isCollapsed, let children = childrenMap[position.id] else { continue }
                let childX = position.x + node.width + hGap
                var cursorY = position.topY + (span.height - span.childrenHeight) * 0.5
                for child in children {
                    positions.append((child, childX, cursorY))
                    cursorY += (spans[child]?.height ?? 48.0) + vGap
                }
            }
        }
        return input.compactMap { byID[$0.id] }
    }

    private static func parseMNHighlightRect(startPos: String, endPos: String) -> CodableRect? {
        let sParts = startPos.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        let eParts = endPos.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard sParts.count == 2, eParts.count == 2 else { return nil }
        let minX = min(sParts[0], eParts[0])
        let maxX = max(sParts[0], eParts[0])
        let minY = min(sParts[1], eParts[1])
        let maxY = max(sParts[1], eParts[1])
        return CodableRect(
            x: minX,
            y: minY,
            width: max(12.0, maxX - minX),
            height: max(14.0, maxY - minY),
            isNormalized: false
        )
    }

    private static func parseMNMindPos(_ raw: String, fallbackIndex: Int) -> (Double, Double) {
        let prefix = raw.components(separatedBy: ";;;").first ?? ""
        let nums = prefix.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if nums.count == 2 {
            return (nums[0] * 0.25, nums[1] * 0.25)
        }
        return (80.0 + Double((fallbackIndex % 4) * 280), 80.0 + Double((fallbackIndex / 4) * 116))
    }

    private static func validateUniqueNoteIDs(in source: OpaquePointer) throws {
        let query = "SELECT ZNOTEID FROM ZBOOKNOTE WHERE ZNOTEID IS NOT NULL AND ZNOTEID != '';"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(source, query, -1, &statement, nil) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(String(cString: sqlite3_errmsg(source)))
        }
        // Match the Swift String equality used by the importer's ID remapping dictionary.
        var seen = Set<String>()
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            let id = colText(statement, 0)
            guard seen.insert(id).inserted else {
                throw MarginDatabaseError.openFailed("Duplicate ZNOTEID in .marginnotes: \(id)")
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(String(cString: sqlite3_errmsg(source)))
        }
    }

    private static func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cStr)
    }

    private static func colBlob(_ stmt: OpaquePointer?, _ idx: Int32) -> Data? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, idx))
        guard count > 0, let ptr = sqlite3_column_blob(stmt, idx) else { return nil }
        return Data(bytes: ptr, count: count)
    }

    private static func tableColumnNames(in db: OpaquePointer, table: String) -> Set<String> {
        var cols = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info('\(table)');", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let name = colText(stmt, 1).uppercased()
                if !name.isEmpty { cols.insert(name) }
            }
        }
        sqlite3_finalize(stmt)
        return cols
    }

    private static func unwrapMN4ArchivedBlobs(_ rawData: Data) -> [Data] {
        var results: [Data] = []
        if rawData.count >= 8, rawData.starts(with: [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]) {
            if let plist = try? PropertyListSerialization.propertyList(from: rawData, options: [], format: nil) {
                collectDataPayloads(from: plist, into: &results)
            }
        }
        results.append(rawData)
        return results
    }

    private static func collectDataPayloads(from obj: Any, into out: inout [Data]) {
        if let d = obj as? Data {
            if !d.isEmpty { out.append(d) }
            return
        }
        if let nsData = obj as? NSData {
            let d = Data(referencing: nsData)
            if !d.isEmpty { out.append(d) }
            return
        }
        if let dict = obj as? NSDictionary {
            if let direct = dict["NS.data"] as? Data, !direct.isEmpty {
                out.append(direct)
            }
            if let objects = dict["$objects"] as? NSArray {
                for item in objects {
                    collectDataPayloads(from: item, into: &out)
                }
            }
            for (_, val) in dict {
                if val is Data || val is NSData {
                    collectDataPayloads(from: val, into: &out)
                }
            }
            return
        }
        if let arr = obj as? NSArray {
            for item in arr {
                collectDataPayloads(from: item, into: &out)
            }
        }
    }

    private static func detectMN4MediaFormat(_ data: Data) -> (ext: String, isImage: Bool, isAudio: Bool)? {
        guard data.count >= 4 else { return nil }
        let bytes = Array(data.prefix(16))
        // PNG
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return ("png", true, false)
        }
        // JPEG
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            return ("jpg", true, false)
        }
        // GIF
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) {
            return ("gif", true, false)
        }
        // TIFF (little-endian & big-endian)
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) {
            return ("tiff", true, false)
        }
        // ISO BMFF audio/video container (m4a / mp4)
        if bytes.count >= 12, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.uppercased() ?? ""
            let ext = brand.hasPrefix("M4A") || brand.hasPrefix("M4B") ? "m4a" : "mp4"
            return (ext, false, true)
        }
        // Apple CoreAudio Format (.caf)
        if bytes.starts(with: [0x63, 0x61, 0x66, 0x66]) {
            return ("caf", false, true)
        }
        // RIFF WAVE (.wav)
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 {
            return ("wav", false, true)
        }
        // MP3 (ID3v2 tag or MPEG frame sync)
        if bytes.starts(with: [0x49, 0x44, 0x33]) ||
           (bytes[0] == 0xFF && (bytes[1] == 0xFB || bytes[1] == 0xF3 || bytes[1] == 0xF2)) {
            return ("mp3", false, true)
        }
        return nil
    }

    private static func extractMD5ReferencesFromMN4Blob(_ blob: Data?, knownMediaKeys: Set<String>) -> [String] {
        guard let blob, !blob.isEmpty, !knownMediaKeys.isEmpty else { return [] }
        var matched: [String] = []
        if blob.count >= 8, blob.starts(with: [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]),
           let plist = try? PropertyListSerialization.propertyList(from: blob, options: [], format: nil) {
            func visit(_ node: Any) {
                if let str = node as? String {
                    for part in str.split(whereSeparator: { $0 == "-" || $0 == "|" || $0 == "," }) {
                        let token = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
                        if knownMediaKeys.contains(token), !matched.contains(token) {
                            matched.append(token)
                        }
                    }
                } else if let dict = node as? NSDictionary {
                    for (_, v) in dict { visit(v) }
                } else if let arr = node as? NSArray {
                    for v in arr { visit(v) }
                }
            }
            visit(plist)
        } else if let text = String(data: blob, encoding: .utf8) {
            for part in text.split(whereSeparator: { $0 == "-" || $0 == "|" || $0 == "," || $0.isWhitespace }) {
                let token = String(part)
                if knownMediaKeys.contains(token), !matched.contains(token) {
                    matched.append(token)
                }
            }
        }
        return matched
    }
}
