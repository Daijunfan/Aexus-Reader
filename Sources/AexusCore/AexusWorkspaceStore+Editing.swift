import Foundation
import CoreFoundation
import Combine
import SwiftUI
import AppKit
import Darwin
import notify


extension AexusWorkspaceStore {
    // MARK: - Excerpt, OCR & Automatic MindMap Insertion

    @discardableResult
    public func createExcerpt(
        documentID: String,
        pageIndex: Int,
        kind: ExcerptKind = .text,
        text: String,
        ocrText: String? = nil,
        imagePath: String? = nil,
        rects: [CodableRect] = [],
        colorIndex: Int? = nil,
        clozeSpans: [ClozeSpan] = [],
        autoAddNode: Bool? = nil,
        insertAsChild: Bool? = nil,
        textGeometryAnchor: ReaderTextGeometryAnchor? = nil,
        mediaRange: MediaTimeRange? = nil
    ) -> (Excerpt, MindMapNode?) {
        guard case .studySet = activeRoute, let ss = activeStudySet else {
            // A reader excerpt belongs to its document. Even an old caller passing
            // autoAddNode=true cannot silently create a learning set or map node.
            var excerpt = Excerpt(
                studySetID: "", documentID: documentID, pageIndex: max(0, pageIndex),
                kind: kind, text: text, ocrText: ocrText, imagePath: imagePath,
                rects: rects, colorIndex: colorIndex ?? activeColorIndex,
                clozeSpans: clozeSpans, isEmphasis: !clozeSpans.isEmpty,
                textGeometryAnchor: textGeometryAnchor, mediaRange: mediaRange
            )
            let undoSnapshot = (isDocumentReaderVisible && activeDocument?.id == documentID)
                ? AexusUndoManager.shared.makeSnapshot(from: self, actionName: "新建文档摘录")
                : nil
            do {
                let (saved, virtualRows) = try performMutation {
                    try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                        guard let document = database.getDocument(id: documentID), !document.isTrashed else { return false }
                        if let mediaRange {
                            guard let info = document.mediaInfo, mediaRange.isContained(in: info) else {
                                throw AexusMediaError.invalidRange
                            }
                        }
                        excerpt.pageIndex = min(excerpt.pageIndex, max(1, document.pageCount) - 1)
                        try database.upsertExcerpt(excerpt)
                        return true
                    }
                }
                guard saved else {
                    showToast("文档已删除或位于回收站")
                    return (excerpt, nil)
                }
                if let undoSnapshot { AexusUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }
                if isDocumentReaderVisible, activeDocument?.id == documentID {
                    reloadActiveDocumentContents()
                }
            } catch {
                showToast("保存文档摘录失败：\(error.localizedDescription)")
            }
            return (excerpt, nil)
        }
        return createExcerptInStudySet(
            studySet: ss,
            documentID: documentID,
            pageIndex: pageIndex,
            kind: kind,
            text: text,
            ocrText: ocrText,
            imagePath: imagePath,
            rects: rects,
            colorIndex: colorIndex ?? activeColorIndex,
            clozeSpans: clozeSpans,
            autoAddNode: autoAddNode ?? ss.autoAddToMindMap,
            insertAsChild: insertAsChild ?? ss.autoInsertAsChild,
            textGeometryAnchor: textGeometryAnchor, mediaRange: mediaRange
        )
    }

    /// Persists notes on the excerpt itself, including when no mind-map card exists.
    @discardableResult
    public func updateExcerptComment(excerptID: String, comment: String) -> Bool {
        let route = activeRoute
        let value: String? = comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : comment
        let undoSnapshot = AexusUndoManager.shared.makeSnapshot(from: self, actionName: "编辑摘录备注")
        var didMutate = false
        do {
            let (saved, virtualRows) = try performMutation {
                try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                    guard var excerpt = database.getExcerpt(id: excerptID),
                          let document = database.getDocument(id: excerpt.documentID), !document.isTrashed else { return false }
                    switch route {
                    case .documentReader(let documentID):
                        guard excerpt.studySetID.isEmpty, excerpt.documentID == documentID else { return false }
                    case .studySet(let studySetID):
                        guard excerpt.studySetID == studySetID,
                              let studySet = database.getStudySet(id: studySetID), !studySet.isTrashed,
                              studySet.documentIDs.contains(excerpt.documentID) else { return false }
                    case .library, .reviewDeck:
                        return false
                    }
                    guard excerpt.commentText != value else { return true }
                    excerpt.commentText = value
                    excerpt.updatedAt = Date()
                    try database.upsertExcerpt(excerpt)
                    didMutate = true
                    return true
                }
            }
            guard saved else {
                showToast("摘录、文档或学习集已不可用")
                return false
            }
            if didMutate, let undoSnapshot { AexusUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }
            if isDocumentReaderVisible {
                reloadActiveDocumentContents()
            } else if let studySet = activeStudySet {
                reloadActiveStudySetContents(for: studySet)
            }
            return true
        } catch {
            showToast("保存摘录备注失败：\(error.localizedDescription)")
            return false
        }
    }

    private func createExcerptInStudySet(
        studySet: StudySet,
        documentID: String,
        pageIndex: Int,
        kind: ExcerptKind,
        text: String,
        ocrText: String?,
        imagePath: String?,
        rects: [CodableRect],
        colorIndex: Int,
        clozeSpans: [ClozeSpan],
        autoAddNode: Bool,
        insertAsChild: Bool,
        textGeometryAnchor: ReaderTextGeometryAnchor? = nil,
        mediaRange: MediaTimeRange? = nil
    ) -> (Excerpt, MindMapNode?) {
        var excerpt = Excerpt(
            studySetID: studySet.id,
            documentID: documentID,
            pageIndex: pageIndex,
            kind: kind,
            text: text,
            ocrText: ocrText,
            imagePath: imagePath,
            rects: rects,
            colorIndex: colorIndex,
            clozeSpans: clozeSpans,
            isEmphasis: !clozeSpans.isEmpty,
            textGeometryAnchor: textGeometryAnchor, mediaRange: mediaRange
        )

        var createdNode = autoAddNode ? prepareReaderCaptureNode(for: excerpt, insertAsChild: insertAsChild) : nil
        excerpt.linkedNodeID = createdNode?.id

        let undoSnapshot = AexusUndoManager.shared.makeSnapshot(from: self, actionName: "新建摘录卡片")
        do {
            let (saved, virtualRows) = try performMutation {
                try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                    guard let currentStudySet = database.getStudySet(id: studySet.id),
                          !currentStudySet.isTrashed, currentStudySet.documentIDs.contains(documentID),
                          let document = database.getDocument(id: documentID), !document.isTrashed else { return false }
                    if let mediaRange {
                        guard let info = document.mediaInfo, mediaRange.isContained(in: info) else {
                            throw AexusMediaError.invalidRange
                        }
                    }
                    excerpt.pageIndex = max(0, min(pageIndex, max(1, document.pageCount) - 1))
                    excerpt.attachedNotebookAnchor = database.attachedNotebookAnchor(
                        in: currentStudySet, notebookID: documentID, pageIndex: excerpt.pageIndex
                    )
                    if var node = createdNode {
                        node.pageIndex = excerpt.pageIndex
                        createdNode = node
                    }
                    try database.upsertExcerpt(excerpt)
                    if let createdNode {
                        if let pid = createdNode.parentID,
                           var parentNode = database.getNode(id: pid),
                           parentNode.isCollapsed {
                            parentNode.isCollapsed = false
                            parentNode.updatedAt = Date()
                            try database.upsertNode(parentNode)
                        }
                        try database.upsertNode(createdNode)
                    }
                    return true
                }
            }
            guard saved else {
                excerpt.linkedNodeID = nil
                showToast("文档或学习集已删除、移除或位于回收站")
                reloadAll()
                return (excerpt, nil)
            }
            if let undoSnapshot { AexusUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }

            excerpts = database.listExcerpts(studySetID: studySet.id)
            nodes = database.listNodes(studySetID: studySet.id)
            if let createdNode {
                focusedNodeID = createdNode.id
                selectedNodeIDs = [createdNode.id]
                layoutRefreshTrigger = UUID()
            }
            return (excerpt, createdNode)
        } catch {
            excerpt.linkedNodeID = nil
            showToast("保存摘录卡片失败：\(error.localizedDescription)")
            return (excerpt, nil)
        }
    }

    func prepareReaderCaptureNode(for excerpt: Excerpt, insertAsChild: Bool) -> MindMapNode {
        let anchorNode = focusedNodeID.flatMap { id in nodes.first(where: { $0.id == id }) }
            ?? activeChildMindMapOwnerID.flatMap { id in nodes.first(where: { $0.id == id }) }
            ?? nodes.first(where: { $0.parentID == nil })
        let targetParentID: String?
        if insertAsChild {
            targetParentID = anchorNode?.id
        } else {
            targetParentID = anchorNode?.parentID ?? anchorNode?.id
        }

        let parentObj = targetParentID.flatMap { pid in nodes.first(where: { $0.id == pid }) }
        let resolvedOwnerID = parentObj.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? activeChildMindMapOwnerID
        let siblings = nodes.filter { $0.parentID == targetParentID && $0.childMindMapOwnerID == resolvedOwnerID }
        let basePosX = (anchorNode?.x ?? 80) + (insertAsChild ? 290 : 0)
        var basePosY = (siblings.last?.y ?? (anchorNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 118)
        while nodes.contains(where: { $0.childMindMapOwnerID == resolvedOwnerID && hypot($0.x - basePosX, $0.y - basePosY) < 8.0 }) {
            basePosY += 118
        }

        let cleanText = (excerpt.ocrText?.isEmpty == false ? excerpt.ocrText! : excerpt.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let nodeBodyText = (!excerpt.clozeSpans.isEmpty && excerpt.ocrText == nil)
            ? excerpt.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines)
            : cleanText
        let shortTitle = excerpt.mediaRange.map { String((cleanText.isEmpty ? $0.label : cleanText).prefix(80)) }
            ?? Self.deriveCardTitle(from: cleanText, pageIndex: excerpt.pageIndex)

        return MindMapNode(
            studySetID: excerpt.studySetID,
            parentID: targetParentID,
            childMindMapOwnerID: resolvedOwnerID,
            title: shortTitle,
            bodyText: nodeBodyText,
            excerptID: excerpt.id,
            documentID: excerpt.documentID,
            pageIndex: excerpt.pageIndex,
            highlightRect: excerpt.rects.first,
            imagePath: excerpt.imagePath,
            colorIndex: excerpt.colorIndex,
            x: basePosX,
            y: basePosY,
            width: 248,
            height: excerpt.imagePath != nil ? 156 : max(84, min(168, Double(60 + (cleanText.count / 22) * 18))),
            sortOrder: siblings.count
        )
    }

    private static func deriveCardTitle(from text: String, pageIndex: Int) -> String {
        AexusTokens.deriveExcerptCardTitle(from: text, pageIndex: pageIndex, fallbackPrefix: "截图摘录")
    }

    nonisolated public static func nextClozeIndex(in text: String, existingSpans: [ClozeSpan] = []) -> Int {
        var maxIdx = existingSpans.map(\.clozeIndex).max() ?? 0
        if let regex = try? NSRegularExpression(pattern: #"\{\{[cC](\d+)::"#) {
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if match.numberOfRanges > 1,
                   let idx = Int(ns.substring(with: match.range(at: 1))),
                   idx > maxIdx {
                    maxIdx = idx
                }
            }
        }
        return max(1, maxIdx + 1)
    }

    nonisolated public static func blockedClozeRanges(
        in rawText: String,
        existingSpans: [ClozeSpan] = []
    ) -> [NSRange] {
        let ns = rawText as NSString
        var blocked: [NSRange] = existingSpans.compactMap { span in
            let r = NSRange(location: span.location, length: span.length)
            guard r.location >= 0, r.length > 0, r.location + r.length <= ns.length else { return nil }
            return r
        }
        for pat in [#"\{\{[^{}]*\}\}"#, #"==[^=\n]+=="#] {
            if let regex = try? NSRegularExpression(pattern: pat) {
                blocked.append(contentsOf: regex.matches(in: rawText, range: NSRange(location: 0, length: ns.length)).map(\.range))
            }
        }
        return blocked
    }

    nonisolated public static func findUnclozedRange(
        of substring: String,
        in rawText: String,
        existingSpans: [ClozeSpan] = []
    ) -> NSRange? {
        guard !substring.isEmpty, !rawText.isEmpty else { return nil }
        let ns = rawText as NSString
        let blocked = blockedClozeRanges(in: rawText, existingSpans: existingSpans)
        var searchStart = 0
        while searchStart < ns.length {
            let candidate = ns.range(
                of: substring,
                options: [],
                range: NSRange(location: searchStart, length: ns.length - searchStart)
            )
            guard candidate.location != NSNotFound else { return nil }
            if !blocked.contains(where: { NSIntersectionRange($0, candidate).length > 0 }) {
                return candidate
            }
            searchStart = candidate.location + 1
        }
        return nil
    }

    public func addClozeToNodeOrExcerpt(nodeID: String, selectedSubstring: String, hint: String? = nil) {
        guard var node = nodes.first(where: { $0.id == nodeID }), !selectedSubstring.isEmpty else { return }
        let linkedExSpans = node.excerptID.flatMap { database.getExcerpt(id: $0)?.clozeSpans } ?? []
        let nextIdx = Self.nextClozeIndex(in: node.title + "\n" + node.bodyText, existingSpans: linkedExSpans)
        let cleanHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hintSuffix = (cleanHint?.isEmpty == false) ? "::\(cleanHint!)" : ""
        let token = "{{c\(nextIdx)::\(selectedSubstring)\(hintSuffix)}}"
        if let nsRange = Self.findUnclozedRange(of: selectedSubstring, in: node.bodyText),
           let swiftRange = Range(nsRange, in: node.bodyText) {
            node.bodyText.replaceSubrange(swiftRange, with: token)
        } else if (node.bodyText.isEmpty || !node.bodyText.contains(selectedSubstring)),
                  let nsRange = Self.findUnclozedRange(of: selectedSubstring, in: node.title),
                  let swiftRange = Range(nsRange, in: node.title) {
            node.title.replaceSubrange(swiftRange, with: token)
        } else if !node.bodyText.contains(selectedSubstring) && !node.title.contains(selectedSubstring) {
            node.bodyText += (node.bodyText.isEmpty ? "" : "\n") + token
        } else {
            return
        }
        let undoSnapshot = AexusUndoManager.shared.makeSnapshot(from: self, actionName: "添加重点挖空")
        node.updatedAt = Date()
        let (saved, virtualRows) = (try? performMutation {
            try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                try database.upsertNode(node)
                if let exID = node.excerptID, var ex = database.getExcerpt(id: exID) {
                    if ex.text.contains("{{") {
                        if !ex.clozeSpans.isEmpty {
                            ex.text = ex.effectiveClozeMarkup
                            ex.clozeSpans.removeAll()
                        }
                        if let r = Self.findUnclozedRange(of: selectedSubstring, in: ex.text) {
                            ex.text = (ex.text as NSString).replacingCharacters(in: r, with: token)
                            ex.isEmphasis = true
                            try database.upsertExcerpt(ex)
                        }
                    } else if let r = Self.findUnclozedRange(of: selectedSubstring, in: ex.text, existingSpans: ex.clozeSpans) {
                        ex.clozeSpans.append(ClozeSpan(
                            clozeIndex: nextIdx,
                            location: r.location,
                            length: r.length,
                            answerText: selectedSubstring,
                            hint: (cleanHint?.isEmpty == false) ? cleanHint : nil
                        ))
                        ex.isEmphasis = true
                        try database.upsertExcerpt(ex)
                    }
                }
                // Keep linked review flashcards synchronized with updated cloze markup (including title-only cloze).
                let effectiveClozeText = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? node.title : node.bodyText
                for var card in database.listFlashcards(studySetID: node.studySetID)
                where card.sourceNodeID == node.id || (node.excerptID != nil && card.sourceExcerptID == node.excerptID) {
                    card.questionMode = .cloze
                    card.clozeMarkup = effectiveClozeText
                    card.backContent = effectiveClozeText
                    if card.isQuestionManuallyEdited != true {
                        card.frontTitle = node.title
                        card.frontPrompt = effectiveClozeText
                    }
                    try database.upsertFlashcard(card)
                }
                return true
            }
        }) ?? (false, nil)
        if saved, let undoSnapshot { AexusUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }
        if let ss = activeStudySet {
            reloadActiveStudySetContents(for: ss)
            allFlashcards = database.listFlashcards()
        }
        showToast("已添加重点挖空 c\(nextIdx)")
    }

    // MARK: - MindMap & Outline Editing Operations

    @discardableResult
    public func createNode(
        title: String,
        bodyText: String = "",
        parentID: String? = nil,
        colorIndex: Int? = nil,
        x: Double? = nil,
        y: Double? = nil
    ) -> MindMapNode? {
        guard case let .studySet(studySetID) = activeRoute,
              activeStudySet?.id == studySetID else { return nil }
        let effectiveParentID = parentID ?? focusedBranchNodeID ?? activeChildMindMapOwnerID
        do {
            let created = try performMutation {
                try database.inTransaction { () throws -> MindMapNode? in
                    guard let owner = database.getStudySet(id: studySetID), !owner.isTrashed else { return nil }
                    let liveNodes = database.listNodes(studySetID: studySetID)
                    var parentNode = effectiveParentID.flatMap { id in liveNodes.first { $0.id == id } }
                    guard effectiveParentID == nil || parentNode != nil else { return nil }
                    let inheritedOwnerID = parentNode.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID }
                        ?? activeChildMindMapOwnerID
                    if let inheritedOwnerID {
                        guard liveNodes.contains(where: { $0.id == inheritedOwnerID }) else { return nil }
                    }
                    let siblings = liveNodes.filter {
                        $0.parentID == effectiveParentID && $0.childMindMapOwnerID == inheritedOwnerID
                    }.sorted { $0.sortOrder < $1.sortOrder }
                    let posX = x ?? ((parentNode?.x ?? 100) + (parentNode != nil ? 290 : 0))
                    var posY = y ?? ((siblings.last?.y ?? (parentNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 114))
                    if x == nil && y == nil {
                        while liveNodes.contains(where: {
                            $0.childMindMapOwnerID == inheritedOwnerID && hypot($0.x - posX, $0.y - posY) < 8.0
                        }) { posY += 114 }
                    }
                    let sourceDocument = activeDocument.flatMap { document in
                        owner.documentIDs.contains(document.id) ? database.getDocument(id: document.id) : nil
                    }.flatMap { $0.isTrashed ? nil : $0 }
                    let node = MindMapNode(
                        studySetID: studySetID, parentID: effectiveParentID,
                        childMindMapOwnerID: inheritedOwnerID, title: title, bodyText: bodyText,
                        documentID: sourceDocument?.id,
                        pageIndex: sourceDocument.map { max(0, min(activePageIndex, max(1, $0.pageCount) - 1)) } ?? 0,
                        colorIndex: colorIndex ?? activeColorIndex, x: posX, y: posY,
                        sortOrder: siblings.count
                    )
                    if var expanded = parentNode, expanded.isCollapsed {
                        expanded.isCollapsed = false
                        expanded.updatedAt = Date()
                        try database.upsertNode(expanded)
                        parentNode = expanded
                    }
                    try database.upsertNode(node)
                    return node
                }
            }
            guard let created else {
                showToast("学习集或父卡片已删除或位于回收站")
                reloadAll()
                return nil
            }
            nodes = database.listNodes(studySetID: studySetID)
            if created.childMindMapOwnerID == activeChildMindMapOwnerID {
                focusedNodeID = created.id
                selectedNodeIDs = [created.id]
            }
            layoutRefreshTrigger = UUID()
            return created
        } catch {
            showToast("保存卡片失败：\(error.localizedDescription)")
            return nil
        }
    }

    public func updateNode(_ node: MindMapNode) {
        guard case let .studySet(studySetID) = activeRoute,
              studySetID == node.studySetID, activeStudySet?.id == studySetID else { return }
        var updated = node
        updated.updatedAt = Date()
        do {
            let saved = try performMutation {
                try database.inTransaction { () throws -> Bool in
                    guard let owner = database.getStudySet(id: studySetID), !owner.isTrashed,
                          let current = database.getNode(id: node.id), current.studySetID == studySetID else { return false }
                    if let parentID = updated.parentID {
                        guard let parent = database.getNode(id: parentID), parent.studySetID == studySetID else { return false }
                    }
                    try database.upsertNode(updated)
                    // Keep linked excerpts' color & linked flashcards' content/color synchronized atomically.
                    if current.colorIndex != updated.colorIndex {
                        var linkedExIDs = Set(updated.mergedExcerptIDs)
                        if let exID = updated.excerptID { linkedExIDs.insert(exID) }
                        for exID in linkedExIDs {
                            if var ex = database.getExcerpt(id: exID), ex.studySetID == studySetID {
                                ex.colorIndex = updated.colorIndex
                                ex.updatedAt = updated.updatedAt
                                try database.upsertExcerpt(ex)
                            }
                        }
                    }
                    let commentAppendix = updated.comments
                        .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                    let combinedBack = [updated.bodyText.trimmingCharacters(in: .whitespacesAndNewlines), commentAppendix]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                    let hasCloze = updated.bodyText.contains("{{") || updated.title.contains("{{")
                    let clozeSource = updated.bodyText.contains("{{") ? updated.bodyText : updated.title
                    for var card in database.listFlashcards(studySetID: studySetID)
                    where card.sourceNodeID == updated.id || (updated.excerptID != nil && card.sourceExcerptID == updated.excerptID) {
                        var cardChanged = false
                        if card.colorIndex != updated.colorIndex { card.colorIndex = updated.colorIndex; cardChanged = true }
                        if card.tags != updated.tags { card.tags = updated.tags; cardChanged = true }
                        if card.isQuestionManuallyEdited != true, !updated.title.isEmpty, card.frontTitle != updated.title {
                            card.frontTitle = updated.title; cardChanged = true
                        }
                        if !combinedBack.isEmpty, card.backContent != combinedBack {
                            card.backContent = combinedBack; cardChanged = true
                        }
                        if hasCloze {
                            if card.clozeMarkup != clozeSource { card.clozeMarkup = clozeSource; cardChanged = true }
                            if card.isQuestionManuallyEdited != true, card.frontPrompt != clozeSource {
                                card.frontPrompt = clozeSource; cardChanged = true
                            }
                        }
                        if card.imagePath != updated.imagePath { card.imagePath = updated.imagePath; cardChanged = true }
                        if cardChanged { try database.upsertFlashcard(card) }
                    }
                    return true
                }
            }
            guard saved else {
                showToast("卡片或学习集已删除或位于回收站")
                reloadAll()
                return
            }
            if let index = nodes.firstIndex(where: { $0.id == updated.id }) {
                nodes[index] = updated
            } else {
                nodes = database.listNodes(studySetID: studySetID)
            }
            excerpts = database.listExcerpts(studySetID: studySetID)
            allFlashcards = database.listFlashcards()
            studySetFlashcards = database.listFlashcards(studySetID: studySetID)
        } catch {
            showToast("保存卡片失败：\(error.localizedDescription)")
        }
    }

    private nonisolated static func outlineSiblingPrecedes(_ lhs: MindMapNode, _ rhs: MindMapNode) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }

    public func reorderNodeRelativeToSibling(movingID: String, targetSiblingID: String, placeBefore: Bool) {
        guard movingID != targetSiblingID,
              let target = nodes.first(where: { $0.id == targetSiblingID }) else { return }
        let siblings = nodes
            .filter { $0.parentID == target.parentID && $0.childMindMapOwnerID == target.childMindMapOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        let targetIdx = siblings.firstIndex(where: { $0.id == targetSiblingID }) ?? siblings.count
        let insertIdx = placeBefore ? targetIdx : (targetIdx + 1)
        reparentNode(nodeID: movingID, newParentID: target.parentID, insertIndex: insertIdx,
                     targetOwnerID: target.childMindMapOwnerID)
    }

    /// The insertion index uses the destination list before the moving node is removed.
    public func reparentNode(nodeID: String, newParentID: String?, insertIndex: Int? = nil) {
        let parent = newParentID.flatMap { id in nodes.first(where: { $0.id == id }) }
        guard newParentID == nil || parent != nil else { return }
        let targetOwnerID: String?
        if let parent {
            targetOwnerID = parent.hasChildMindMap ? parent.id : parent.childMindMapOwnerID
        } else {
            targetOwnerID = activeChildMindMapOwnerID
        }
        reparentNode(nodeID: nodeID, newParentID: newParentID, insertIndex: insertIndex,
                     targetOwnerID: targetOwnerID)
    }

    private func reparentNode(nodeID: String, newParentID: String?, insertIndex: Int?, targetOwnerID: String?) {
        guard let ss = activeStudySet,
              var moving = nodes.first(where: { $0.id == nodeID }),
              nodeID != newParentID else { return }

        // Prevent both structural and child-mindmap ownership cycles.
        let descendants = collectSubtreeIDs(rootID: nodeID, in: nodes, includeChildMindMapOwned: true)
        if let newParentID, descendants.contains(newParentID) { return }
        if let targetOwnerID, descendants.contains(targetOwnerID) { return }

        let previousParentID = moving.parentID
        let previousOwnerID = moving.childMindMapOwnerID
        let previousSiblings = nodes
            .filter { $0.parentID == previousParentID && $0.childMindMapOwnerID == previousOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        let sameList = previousParentID == newParentID && previousOwnerID == targetOwnerID
        let oldIdxInSameParent = sameList
            ? previousSiblings.firstIndex(where: { $0.id == nodeID })
            : nil

        let newParentNode = newParentID.flatMap { pid in nodes.first(where: { $0.id == pid }) }
        let ownerChanged = (previousOwnerID != targetOwnerID)
        moving.parentID = newParentID
        moving.childMindMapOwnerID = targetOwnerID

        var siblings = nodes
            .filter { $0.parentID == newParentID && $0.id != nodeID && $0.childMindMapOwnerID == targetOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        var adjustedInsert = insertIndex ?? siblings.count
        if let oldIdx = oldIdxInSameParent, let reqIdx = insertIndex, oldIdx < reqIdx {
            adjustedInsert = reqIdx - 1
        }
        let clampedIdx = min(siblings.count, max(0, adjustedInsert))
        siblings.insert(moving, at: clampedIdx)

        var sameScopeDescendantIDs: Set<String> = []
        if ownerChanged {
            var queue: [String] = moving.hasChildMindMap ? [] : [nodeID]
            while let cur = queue.popLast() {
                for child in nodes where child.parentID == cur && child.id != nodeID && !sameScopeDescendantIDs.contains(child.id) {
                    sameScopeDescendantIDs.insert(child.id)
                    if !child.hasChildMindMap {
                        queue.append(child.id)
                    }
                }
            }
        }

        performMutation {
            try? database.inTransaction {
                if !sameList {
                    for (index, var sourceSibling) in previousSiblings.filter({ $0.id != nodeID }).enumerated() {
                        sourceSibling.sortOrder = index
                        sourceSibling.updatedAt = Date()
                        try database.upsertNode(sourceSibling)
                    }
                }
                if let newParentNode, var p = database.getNode(id: newParentNode.id), p.isCollapsed {
                    p.isCollapsed = false
                    try database.upsertNode(p)
                }
                for (i, var sib) in siblings.enumerated() {
                    sib.sortOrder = i
                    sib.updatedAt = Date()
                    try database.upsertNode(sib)
                }
                if ownerChanged && !sameScopeDescendantIDs.isEmpty {
                    let liveMap = Dictionary(uniqueKeysWithValues: database.listNodes(studySetID: ss.id).map { ($0.id, $0) })
                    for descID in sameScopeDescendantIDs {
                        if var desc = liveMap[descID] {
                            desc.childMindMapOwnerID = targetOwnerID
                            try database.upsertNode(desc)
                        }
                    }
                }
                if let oldOwnerID = previousOwnerID, oldOwnerID != targetOwnerID {
                    let liveAfter = database.listNodes(studySetID: ss.id)
                    if !liveAfter.contains(where: { $0.childMindMapOwnerID == oldOwnerID }),
                       var oldOwner = liveAfter.first(where: { $0.id == oldOwnerID }),
                       oldOwner.hasChildMindMap {
                        oldOwner.hasChildMindMap = false
                        try database.upsertNode(oldOwner)
                    }
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        layoutRefreshTrigger = UUID()
    }

    /// Aexus Reader Drag-to-Merge Cards
    public func mergeNodes(sourceIDs: [String], intoTargetID targetID: String) {
        guard let ss = activeStudySet,
              var target = nodes.first(where: { $0.id == targetID }) else { return }
        // Guard against merging an ancestor into its own descendant (which would orphan the subtree)
        var seenSourceIDs = Set<String>()
        let sources = sourceIDs
            .filter { $0 != targetID }
            .filter { srcID in !collectSubtreeIDs(rootID: srcID, in: nodes, includeChildMindMapOwned: true).contains(targetID) }
            .compactMap { id -> MindMapNode? in
                guard seenSourceIDs.insert(id).inserted else { return nil }
                return nodes.first(where: { $0.id == id })
            }
        guard !sources.isEmpty else { return }
        let mergedSourceSet = Set(sources.map(\.id))
        let targetHadChildMapOriginally = target.hasChildMindMap
        let sourceChildMapOwners = Set(sources.filter(\.hasChildMindMap).map(\.id))
        var affectedOldOwnerIDs = Set(sources.compactMap(\.childMindMapOwnerID))

        performMutation {
            try? database.inTransaction {
                let initialNodes = database.listNodes(studySetID: ss.id)
                let preMergeOwnedSurvivorIDs = Set(
                    initialNodes.filter { n in
                        n.id != target.id &&
                        !mergedSourceSet.contains(n.id) &&
                        ((targetHadChildMapOriginally && n.childMindMapOwnerID == target.id) ||
                         (n.childMindMapOwnerID.map { sourceChildMapOwners.contains($0) } ?? false))
                    }.map(\.id)
                )

                for src in sources {
                    if !src.bodyText.isEmpty {
                        target.bodyText = [target.bodyText, src.bodyText]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n\n")
                    } else if !src.title.isEmpty && src.title != target.title {
                        target.comments.append(CommentBlock(kind: .plainText, content: src.title))
                    }
                    if let exID = src.excerptID, exID != target.excerptID, !target.mergedExcerptIDs.contains(exID) {
                        if target.excerptID == nil {
                            target.excerptID = exID
                            if var ex = database.getExcerpt(id: exID) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                                target.documentID = ex.documentID
                                target.pageIndex = ex.pageIndex
                                target.highlightRect = ex.rects.first
                            }
                        } else {
                            target.mergedExcerptIDs.append(exID)
                            if var ex = database.getExcerpt(id: exID) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                            }
                        }
                    }
                    for mergedEx in src.mergedExcerptIDs where mergedEx != target.excerptID {
                        if target.excerptID == nil {
                            target.excerptID = mergedEx
                            if var ex = database.getExcerpt(id: mergedEx) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                                target.documentID = ex.documentID
                                target.pageIndex = ex.pageIndex
                                target.highlightRect = ex.rects.first
                            }
                        } else {
                            if !target.mergedExcerptIDs.contains(mergedEx) {
                                target.mergedExcerptIDs.append(mergedEx)
                            }
                            if var ex = database.getExcerpt(id: mergedEx) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                            }
                        }
                    }
                    target.comments.append(contentsOf: src.comments)
                    for tag in src.tags where !target.tags.contains(tag) {
                        target.tags.append(tag)
                    }
                    if target.imagePath == nil, let img = src.imagePath {
                        target.imagePath = img
                    }

                    let currentNodes = database.listNodes(studySetID: ss.id)
                    for var child in currentNodes
                    where !mergedSourceSet.contains(child.id) && child.id != target.id && (child.parentID == src.id || child.childMindMapOwnerID == src.id) {
                        if let oldOwner = child.childMindMapOwnerID {
                            affectedOldOwnerIDs.insert(oldOwner)
                        }
                        if child.parentID == src.id {
                            child.parentID = target.id
                        }
                        if child.childMindMapOwnerID == src.id {
                            child.childMindMapOwnerID = target.id
                        }
                        try database.upsertNode(child)
                    }
                }

                for var card in database.listFlashcards(studySetID: ss.id)
                where card.sourceNodeID.map({ mergedSourceSet.contains($0) }) == true {
                    card.sourceNodeID = target.id
                    card.colorIndex = target.colorIndex
                    try database.upsertFlashcard(card)
                }
                for src in sources {
                    try database.deleteNode(id: src.id)
                }
                for link in database.listCrossLinks(studySetID: ss.id)
                where mergedSourceSet.contains(link.sourceNodeID) || mergedSourceSet.contains(link.targetNodeID) {
                    try database.deleteCrossLink(id: link.id)
                }
                for var peer in database.listNodes(studySetID: ss.id)
                where peer.id != target.id && !mergedSourceSet.contains(peer.id) && !Set(peer.linkedNodeIDs).isDisjoint(with: mergedSourceSet) {
                    peer.linkedNodeIDs.removeAll { mergedSourceSet.contains($0) }
                    try database.upsertNode(peer)
                }

                var postNodes = database.listNodes(studySetID: ss.id)
                let survivingIDs = Set(postNodes.filter { $0.id != target.id && !mergedSourceSet.contains($0.id) }.map(\.id))
                let targetHasActualOwnedMembers = !preMergeOwnedSurvivorIDs.isDisjoint(with: survivingIDs)
                target.hasChildMindMap = targetHasActualOwnedMembers
                let finalChildOwnerScope: String? = target.hasChildMindMap ? target.id : target.childMindMapOwnerID

                var unifyByID = Dictionary(uniqueKeysWithValues: postNodes.map { ($0.id, $0) })
                var unifyQueue: [String] = []
                var unifyVisited: Set<String> = []
                for var rootChild in postNodes
                where rootChild.id != target.id && !mergedSourceSet.contains(rootChild.id) &&
                      (rootChild.parentID == target.id || preMergeOwnedSurvivorIDs.contains(rootChild.id)) {
                    guard unifyVisited.insert(rootChild.id).inserted else { continue }
                    // Preserve nested Child MindMap owners' descendants; only unify rootChild itself + non-nested subtree
                    if rootChild.childMindMapOwnerID != finalChildOwnerScope {
                        if let prevO = rootChild.childMindMapOwnerID { affectedOldOwnerIDs.insert(prevO) }
                        rootChild.childMindMapOwnerID = finalChildOwnerScope
                        unifyByID[rootChild.id] = rootChild
                        try database.upsertNode(rootChild)
                    }
                    if !rootChild.hasChildMindMap {
                        unifyQueue.append(rootChild.id)
                    }
                }
                while let curID = unifyQueue.popLast() {
                    for var desc in unifyByID.values
                    where desc.parentID == curID && desc.id != target.id && !mergedSourceSet.contains(desc.id) && !unifyVisited.contains(desc.id) {
                        unifyVisited.insert(desc.id)
                        if desc.childMindMapOwnerID != finalChildOwnerScope {
                            if let prevO = desc.childMindMapOwnerID { affectedOldOwnerIDs.insert(prevO) }
                            desc.childMindMapOwnerID = finalChildOwnerScope
                            unifyByID[desc.id] = desc
                            try database.upsertNode(desc)
                        }
                        if !desc.hasChildMindMap {
                            unifyQueue.append(desc.id)
                        }
                    }
                }

                postNodes = database.listNodes(studySetID: ss.id)
                for oldOwnerID in affectedOldOwnerIDs where oldOwnerID != target.id && !mergedSourceSet.contains(oldOwnerID) {
                    if !postNodes.contains(where: { $0.childMindMapOwnerID == oldOwnerID }),
                       var oldOwner = postNodes.first(where: { $0.id == oldOwnerID }),
                       oldOwner.hasChildMindMap {
                        oldOwner.hasChildMindMap = false
                        try database.upsertNode(oldOwner)
                    }
                }
                target.linkedNodeIDs.removeAll { mergedSourceSet.contains($0) || $0 == target.id }
                target.height = min(260, target.height + Double(sources.count * 34))
                target.updatedAt = Date()
                try database.upsertNode(target)
            }
        }
        reloadActiveStudySetContents(for: ss)
        if activeChildMindMapOwnerID == target.id && !target.hasChildMindMap {
            activeChildMindMapOwnerID = nil
        }
        focusedNodeID = target.id
        selectedNodeIDs = [target.id]
        layoutRefreshTrigger = UUID()
        showToast("已合并 \(sources.count + 1) 张卡片")
    }

    public func indentNodeInOutline(_ nodeID: String) {
        guard let current = nodes.first(where: { $0.id == nodeID }) else { return }
        let siblings = nodes
            .filter { $0.parentID == current.parentID && $0.childMindMapOwnerID == current.childMindMapOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        guard let idx = siblings.firstIndex(where: { $0.id == nodeID }), idx > 0 else { return }
        let previousSibling = siblings[idx - 1]
        reparentNode(nodeID: nodeID, newParentID: previousSibling.id)
    }

    public func outdentNodeInOutline(_ nodeID: String) {
        guard let current = nodes.first(where: { $0.id == nodeID }),
              let parentID = current.parentID,
              parentID != activeChildMindMapOwnerID,
              parentID != focusedBranchNodeID,
              let parent = nodes.first(where: { $0.id == parentID }) else { return }
        let siblings = nodes
            .filter { $0.parentID == parent.parentID && $0.childMindMapOwnerID == parent.childMindMapOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        guard let parentIndex = siblings.firstIndex(where: { $0.id == parent.id }) else { return }
        reparentNode(nodeID: nodeID, newParentID: parent.parentID, insertIndex: parentIndex + 1,
                     targetOwnerID: parent.childMindMapOwnerID)
    }

    public func toggleNodeCollapse(_ nodeID: String) {
        guard var node = nodes.first(where: { $0.id == nodeID }) else { return }
        node.isCollapsed.toggle()
        updateNode(node)
        layoutRefreshTrigger = UUID()
    }

    public func deleteNodes(ids: Set<String>) {
        guard let ss = activeStudySet, !ids.isEmpty else { return }
        var allToDelete = Set<String>()
        for id in ids {
            allToDelete.formUnion(collectSubtreeIDs(rootID: id, in: nodes, includeChildMindMapOwned: true))
        }
        let preDeleteFrames = database.listFrames(studySetID: ss.id)
        let originallyNonEmptyFrameIDs = Set(preDeleteFrames.filter { !$0.nodeIDs.isEmpty }.map(\.id))
        performMutation {
            try? database.inTransaction {
                for id in allToDelete {
                    try database.deleteNode(id: id)
                }
                let survivingNodes = database.listNodes(studySetID: ss.id)
                let survivingNodeIDs = Set(survivingNodes.map(\.id))
                var survivingReferencedExcerptIDs = Set<String>()
                for node in survivingNodes {
                    if let exID = node.excerptID { survivingReferencedExcerptIDs.insert(exID) }
                    for mergedID in node.mergedExcerptIDs { survivingReferencedExcerptIDs.insert(mergedID) }
                }
                for var ex in database.listExcerpts(studySetID: ss.id) where ex.linkedNodeID != nil && allToDelete.contains(ex.linkedNodeID!) {
                    if !survivingReferencedExcerptIDs.contains(ex.id) {
                        // Delete exclusively-linked excerpt highlights atomically with their card.
                        try database.deleteExcerpt(id: ex.id)
                    } else {
                        ex.linkedNodeID = nil
                        try database.upsertExcerpt(ex)
                    }
                }
                for var frame in database.listFrames(studySetID: ss.id) {
                    let originalCount = frame.nodeIDs.count
                    frame.nodeIDs.removeAll { allToDelete.contains($0) || !survivingNodeIDs.contains($0) }
                    let ownerDeleted: Bool = {
                        guard let fOwner = frame.childMindMapOwnerID else { return false }
                        return allToDelete.contains(fOwner) || !survivingNodeIDs.contains(fOwner)
                    }()
                    let becameEmptyAfterMemberDeletion = originallyNonEmptyFrameIDs.contains(frame.id) && frame.nodeIDs.isEmpty
                    if ownerDeleted || becameEmptyAfterMemberDeletion {
                        try database.deleteFrame(id: frame.id)
                    } else if frame.nodeIDs.count != originalCount {
                        try database.upsertFrame(frame)
                    }
                }
                for link in database.listCrossLinks(studySetID: ss.id) where allToDelete.contains(link.sourceNodeID) || allToDelete.contains(link.targetNodeID) {
                    try database.deleteCrossLink(id: link.id)
                }
                for var peer in database.listNodes(studySetID: ss.id) where !allToDelete.contains(peer.id) && !Set(peer.linkedNodeIDs).isDisjoint(with: allToDelete) {
                    peer.linkedNodeIDs.removeAll { allToDelete.contains($0) }
                    try database.upsertNode(peer)
                }
            }
        }
        reloadActiveStudySetContents(for: ss)
        selectedNodeIDs.removeAll()
        if let activeOwner = activeChildMindMapOwnerID {
            if allToDelete.contains(activeOwner) || nodes.first(where: { $0.id == activeOwner })?.hasChildMindMap != true {
                activeChildMindMapOwnerID = nil
            }
        }
        if let branchFocus = focusedBranchNodeID,
           allToDelete.contains(branchFocus) || !nodes.contains(where: { $0.id == branchFocus }) {
            focusedBranchNodeID = nil
        }
        let visibleIDs = Set(visibleMindMapNodes.map(\.id))
        if let f = focusedNodeID, allToDelete.contains(f) || !visibleIDs.contains(f) {
            focusedNodeID = visibleMindMapNodes.first(where: { $0.parentID == nil })?.id ?? visibleMindMapNodes.first?.id
        }
        layoutRefreshTrigger = UUID()
    }

    public func createFrame(title: String = "知识分组", nodeIDs: [String], colorIndex: Int? = nil, explicitRect: CGRect? = nil) {
        guard let ss = activeStudySet else { return }
        let memberNodes = nodes.filter { nodeIDs.contains($0.id) }
        let bounding: CGRect
        if let first = memberNodes.first {
            bounding = memberNodes.dropFirst().reduce(first.frameRect) { $0.union($1.frameRect) }.insetBy(dx: -26, dy: -32)
        } else if let explicitRect, explicitRect.width > 20, explicitRect.height > 20 {
            bounding = explicitRect
        } else {
            bounding = CGRect(x: 120, y: 120, width: 380, height: 240)
        }
        let frame = MindMapFrame(
            studySetID: ss.id,
            childMindMapOwnerID: activeChildMindMapOwnerID,
            title: title,
            nodeIDs: nodeIDs,
            rect: CodableRect(bounding),
            colorIndex: colorIndex ?? activeColorIndex
        )
        performMutation { try? database.upsertFrame(frame) }
        frames = database.listFrames(studySetID: ss.id)
    }

    public func createCrossLink(sourceNodeID: String, targetNodeID: String, label: String = "关联", style: CrossLinkStyle = .curvedArrow) {
        guard let ss = activeStudySet, sourceNodeID != targetNodeID else { return }
        let link = CrossLink(
            studySetID: ss.id,
            sourceNodeID: sourceNodeID,
            targetNodeID: targetNodeID,
            label: label,
            colorIndex: activeColorIndex,
            style: style
        )
        performMutation {
            try? database.inTransaction {
                try database.upsertCrossLink(link)
                if var src = nodes.first(where: { $0.id == sourceNodeID }), !src.linkedNodeIDs.contains(targetNodeID) {
                    src.linkedNodeIDs.append(targetNodeID)
                    try database.upsertNode(src)
                }
                if var dst = nodes.first(where: { $0.id == targetNodeID }), !dst.linkedNodeIDs.contains(sourceNodeID) {
                    dst.linkedNodeIDs.append(sourceNodeID)
                    try database.upsertNode(dst)
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        crossLinks = database.listCrossLinks(studySetID: ss.id)
        showToast("已建立跨节点关联线")
    }

    public func deleteCrossLink(id: String) {
        guard let ss = activeStudySet,
              let existing = crossLinks.first(where: { $0.id == id }) else { return }
        AexusUndoManager.shared.recordSnapshot(in: self, actionName: "删除关联线")
        let remainingOther = crossLinks.contains {
            $0.id != id &&
            (($0.sourceNodeID == existing.sourceNodeID && $0.targetNodeID == existing.targetNodeID) ||
             ($0.sourceNodeID == existing.targetNodeID && $0.targetNodeID == existing.sourceNodeID))
        }
        performMutation {
            try? database.inTransaction {
                try database.deleteCrossLink(id: id)
                if !remainingOther {
                    if var src = nodes.first(where: { $0.id == existing.sourceNodeID }) {
                        src.linkedNodeIDs.removeAll { $0 == existing.targetNodeID }
                        try database.upsertNode(src)
                    }
                    if var dst = nodes.first(where: { $0.id == existing.targetNodeID }) {
                        dst.linkedNodeIDs.removeAll { $0 == existing.sourceNodeID }
                        try database.upsertNode(dst)
                    }
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        crossLinks = database.listCrossLinks(studySetID: ss.id)
        layoutRefreshTrigger = UUID()
        showToast("已删除跨节点关联线")
    }

    public func convertBranchToChildMindMap(nodeID: String) {
        guard let ss = activeStudySet,
              var root = nodes.first(where: { $0.id == nodeID }) else { return }
        AexusUndoManager.shared.recordSnapshot(in: self, actionName: "转为子脑图")
        let priorOwner = root.childMindMapOwnerID
        let nodeByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var directSubtree = Set<String>()
        var childrenMap: [String: [MindMapNode]] = [:]
        for n in nodes {
            if let pid = n.parentID { childrenMap[pid, default: []].append(n) }
        }
        var queue = childrenMap[nodeID] ?? []
        while let cur = queue.popLast() {
            guard cur.childMindMapOwnerID == priorOwner else { continue }
            directSubtree.insert(cur.id)
            if !cur.hasChildMindMap {
                queue.append(contentsOf: childrenMap[cur.id] ?? [])
            }
        }
        performMutation {
            try? database.inTransaction {
                root.hasChildMindMap = true
                try database.upsertNode(root)
                for id in directSubtree {
                    if var desc = nodeByID[id] {
                        desc.childMindMapOwnerID = nodeID
                        try database.upsertNode(desc)
                    }
                }
                for var frame in database.listFrames(studySetID: ss.id)
                where frame.childMindMapOwnerID == priorOwner && !frame.nodeIDs.isEmpty {
                    if frame.nodeIDs.allSatisfy({ directSubtree.contains($0) }) {
                        frame.childMindMapOwnerID = nodeID
                        try database.upsertFrame(frame)
                    }
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        frames = database.listFrames(studySetID: ss.id)
        activeChildMindMapOwnerID = nodeID
        focusedBranchNodeID = nil
        focusedNodeID = nodeID
        selectedNodeIDs = [nodeID]
        mindMapCenterTrigger = UUID()
        layoutRefreshTrigger = UUID()
        showToast("已开启子脑图：\(root.title)")
    }

    // MARK: - Bidirectional Instant Jump + Pulse Highlight

    public func jumpToPDFSource(ofNodeID nodeID: String) {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let fallbackDocID = activeDocument?.id ?? activeStudySet?.activeDocumentID ?? activeStudySet?.documentIDs.first
        let docID = node.documentID ?? fallbackDocID
        guard let docID, let liveDoc = database.getDocument(id: docID), !liveDoc.isTrashed else {
            showToast("源文档已删除或位于回收站")
            return
        }
        _ = resolveCachedOrDBDocument(docID)
        let pageIdx = node.pageIndex ?? 0
        var rect = node.highlightRect
        let linkedExcerpt = node.excerptID.flatMap(database.getExcerpt(id:))
        if let ex = linkedExcerpt, !ex.rects.isEmpty {
            let first = ex.rects[0]
            let unionCGRect = ex.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
            rect = CodableRect(unionCGRect, isNormalized: first.isNormalized)
        }

        if let prevDocID = activeDocument?.id {
            recordReadingJump(fromDocID: prevDocID, fromPage: activePageIndex)
        }
        if activeStudySet?.viewMode == .outlineOnly {
            updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
        } else if activeStudySet?.viewMode == .mindMapOnly || activeStudySet?.viewMode == .reviewMode {
            updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
        }
        if let ssID = activeStudySet?.id, !(activeStudySet?.documentIDs.contains(docID) ?? false),
           database.getDocument(id: docID) != nil {
            attachDocument(docID, toStudySetID: ssID)
        }
        if activeDocument?.id != docID {
            selectMountedDocument(docID)
        }
        if liveDoc.format != .media { updateDocumentProgress(documentID: docID, pageIndex: pageIdx) }
        latestPulseJump = PulseJumpRequest(
            studySetID: activeStudySet?.id,
            documentID: docID,
            pageIndex: pageIdx,
            highlightRect: rect,
            excerptID: node.excerptID,
            nodeID: node.id,
            mediaRange: linkedExcerpt?.mediaRange
        )
    }

    public func jumpToPDFSource(ofExcerpt excerpt: Excerpt) {
        jumpToPDFSource(ofExcerpt: excerpt, nodeID: excerpt.linkedNodeID)
    }

    func jumpToPDFSource(ofExcerpt excerpt: Excerpt, nodeID: String?) {
        guard let document = database.getDocument(id: excerpt.documentID), !document.isTrashed else {
            showToast("源文档已删除或位于回收站")
            return
        }
        if let previousDocumentID = activeDocument?.id {
            recordReadingJump(fromDocID: previousDocumentID, fromPage: activePageIndex)
        }
        if isDocumentReaderVisible || excerpt.studySetID.isEmpty {
            if activeRoute != .documentReader(documentID: document.id) { openDocument(document) }
        } else if let studySet = database.getStudySet(id: excerpt.studySetID),
                  !studySet.isTrashed, studySet.documentIDs.contains(document.id) {
            if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
            selectMountedDocument(document.id)
            if let mode = activeStudySet?.viewMode {
                if mode == .outlineOnly {
                    updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
                } else if mode == .mindMapOnly || mode == .reviewMode {
                    updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                }
            }
        } else {
            // Following a source does not silently attach it to a different learning set.
            openDocument(document)
        }
        guard activeDocument?.id == document.id else { return }
        if document.format != .media { updateDocumentProgress(documentID: document.id, pageIndex: excerpt.pageIndex) }
        let unionRect: CodableRect?
        if let first = excerpt.rects.first {
            let merged = excerpt.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
            unionRect = CodableRect(merged, isNormalized: first.isNormalized)
        } else {
            unionRect = nil
        }
        latestPulseJump = PulseJumpRequest(
            studySetID: isDocumentReaderVisible ? nil : activeStudySet?.id,
            documentID: document.id,
            pageIndex: activePageIndex,
            highlightRect: unionRect,
            excerptID: excerpt.id,
            nodeID: isDocumentReaderVisible ? nil : nodeID,
            mediaRange: excerpt.mediaRange
        )
    }

    /// Automatic document-to-map following never changes a route, pane layout,
    /// child-map scope, branch focus, filters, or collapsed branches.
    /// Explicit "Locate in mind map" commands continue to use jumpToMindMapNode.
    @discardableResult
    public func focusLinkedMindMapNodeGently(_ nodeID: String) -> Bool {
        guard studyLinkMode.linksDocumentToMap,
              case .studySet(let studyID) = activeRoute,
              let study = activeStudySet, study.id == studyID, !study.isTrashed,
              (study.viewMode == .splitDocAndMindMap && isMindMapVisible) || study.viewMode == .splitDocAndOutline,
              let document = activeDocument, !document.isTrashed,
              study.documentIDs.contains(document.id),
              visibleMindMapNodes.contains(where: { $0.id == nodeID && $0.studySetID == studyID }) else {
            return false
        }
        if focusedNodeID != nodeID { focusedNodeID = nodeID }
        let selection: Set<String> = [nodeID]
        if selectedNodeIDs != selection { selectedNodeIDs = selection }
        // Repeated selection still recenters after a manual pan; no reader pulse is emitted.
        mindMapCenterTrigger = UUID()
        return true
    }

    struct MapTarget {
        let study: StudySet
        let id: String
        let topicID: UUID?
        let ownerID: String?
        let sourceIDs: [String]
        let legacy: MindMapNode?
    }

    func mapTarget(_ selector: String, studyID: String? = nil) throws -> MapTarget? {
        let legacy = database.getNode(id: selector)
        func match(_ study: StudySet) throws -> MapTarget? {
            guard !study.isTrashed else { return nil }
            if let saved = try database.studyMindMap(id: study.id) {
                let book = try StudyMindMapMigration.decodeWorkbook(saved.payload)
                guard let id = (try? StudyMindMapMigration.resolveTopics([selector], in: book))?[selector] else { return nil }
                for sheet in book.sheets {
                    guard let topic = sheet.find(id) else { continue }
                    if legacy?.studySetID == study.id, id != StudyMindMapMigration.topicID(selector),
                       topic.extras[StudyMindMapMigration.legacyTopicKey] != .string(selector) { return nil }
                    let owner: String?
                    if case .string(let value)? = sheet.extras[StudyMindMapMigration.legacyMapKey] { owner = value } else { owner = nil }
                    return MapTarget(study: study, id: legacy?.studySetID == study.id ? selector : id.uuidString,
                                     topicID: id, ownerID: owner, sourceIDs: StudyMindMapMigration.excerptIDs(for: topic), legacy: nil)
                }
                return nil
            }
            guard let legacy, legacy.studySetID == study.id else { return nil }
            return MapTarget(study: study, id: legacy.id, topicID: nil, ownerID: legacy.childMindMapOwnerID, sourceIDs: [], legacy: legacy)
        }
        if let studyID, !studyID.isEmpty { return try database.getStudySet(id: studyID).flatMap(match) }
        if let active = activeStudySet, let target = try match(active) { return target }
        if let legacy, let study = database.getStudySet(id: legacy.studySetID) { return try match(study) }
        var result: MapTarget?
        for study in database.listStudySets(includeTrashed: false) where study.id != activeStudySet?.id {
            if let target = try match(study) {
                guard result == nil else { return nil }
                result = target
            }
        }
        return result
    }

    public func consumeStudyMindMapFocus(_ request: StudyMindMapFocusRequest) {
        if pendingStudyMindMapFocus == request { pendingStudyMindMapFocus = nil }
    }

    public func jumpToMindMapNode(_ nodeID: String) {
        do {
            if let target = try mapTarget(nodeID) { jumpToMindMapNode(target) }
        } catch { showToast(error.localizedDescription) }
    }

    func jumpToMindMapNode(_ target: MapTarget) {
        if activeRoute != .studySet(studySetID: target.study.id) { openStudySet(target.study) }
        guard activeRoute == .studySet(studySetID: target.study.id) else { return }
        if let vm = activeStudySet?.viewMode,
           (vm == .docOnly || vm == .reviewMode || vm == .outlineOnly || vm == .splitDocAndOutline) {
            updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
        }
        if let topicID = target.topicID {
            activeChildMindMapOwnerID = target.ownerID
            focusedNodeID = target.id
            selectedNodeIDs = [target.id]
            mindMapCenterTrigger = UUID()
            pendingStudyMindMapFocus = .init(studyID: target.study.id, topicID: topicID)
            return
        }
        guard let node = target.legacy else { return }
        let nodeID = node.id
        // Auto-unfold any collapsed ancestors so target node is guaranteed visible
        let nodeMap = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var cursor = node.parentID
        var unfoldedAny = false
        var guardDepth = 0
        performMutation {
            while let pid = cursor, guardDepth < 128 {
                guardDepth += 1
                if var anc = nodeMap[pid], anc.isCollapsed {
                    anc.isCollapsed = false
                    try? database.upsertNode(anc)
                    unfoldedAny = true
                }
                cursor = nodeMap[pid]?.parentID
            }
        }
        if unfoldedAny, let ss = activeStudySet {
            nodes = database.listNodes(studySetID: ss.id)
            layoutRefreshTrigger = UUID()
        }
        if let focusRoot = focusedBranchNodeID {
            let sub = collectSubtreeIDs(rootID: focusRoot, in: nodes)
            if !sub.contains(nodeID) {
                focusedBranchNodeID = nil
            }
        }
        activeChildMindMapOwnerID = node.childMindMapOwnerID
        focusedNodeID = nodeID
        selectedNodeIDs = [nodeID]
        mindMapCenterTrigger = UUID()
        pendingStudyMindMapFocus = .init(studyID: node.studySetID, topicID: StudyMindMapMigration.topicID(nodeID))
    }

}
