import SwiftUI
import AexusCore

/// Target payload for the 5-theme direct permanent delete confirmation sheet.
enum LibraryDirectDeleteTarget: Identifiable, Equatable {
    case documents(ids: Set<String>, titles: [String])
    case studySets(ids: Set<String>, titles: [String])

    var id: String {
        switch self {
        case .documents(let ids, _):
            return "docs:" + ids.sorted().joined(separator: ",")
        case .studySets(let ids, _):
            return "sets:" + ids.sorted().joined(separator: ",")
        }
    }

    var titleText: String {
        switch self {
        case .documents(let ids, _):
            return ids.count > 1 ? "直接彻底删除 \(ids.count) 个文档" : "直接彻底删除文档"
        case .studySets(let ids, _):
            return ids.count > 1 ? "直接彻底删除 \(ids.count) 个学习集" : "直接彻底删除学习集"
        }
    }

    var messageText: String {
        switch self {
        case .documents(let ids, let titles):
            if ids.count == 1, let first = titles.first, !first.isEmpty {
                return "确定直接彻底删除「\(first)」？删除后无法恢复；仅删除应用数据库内的副本，不会影响原本地文件。"
            }
            return "确定直接彻底删除所选 \(ids.count) 个文档？删除后无法恢复；仅删除应用数据库内的副本，不会影响原本地文件。"
        case .studySets(let ids, let titles):
            if ids.count == 1, let first = titles.first, !first.isEmpty {
                return "确定直接彻底删除学习集「\(first)」？将删除脑图卡片与复习记录（不会影响原本地文件），删除后无法恢复。"
            }
            return "确定直接彻底删除所选 \(ids.count) 个学习集？将删除脑图卡片与复习记录（不会影响原本地文件），删除后无法恢复。"
        }
    }
}

/// 5-theme destructive confirmation sheet for direct permanent deletion.
@MainActor
struct LibraryDirectDeleteConfirmationSheet: View {
    @ObservedObject var store: AexusWorkspaceStore
    let target: LibraryDirectDeleteTarget
    let onDismiss: () -> Void
    var onConfirmed: (() -> Void)? = nil

    private var palette: AexusThemePalette { store.palette }

    private func performDelete() {
        let targetToDelete = target
        let storeRef = store
        let confirmedHandler = onConfirmed
        onDismiss()
        DispatchQueue.main.async {
            switch targetToDelete {
            case .documents(let ids, _):
                storeRef.libraryDeleteDocumentsPermanently(ids: ids)
            case .studySets(let ids, _):
                storeRef.libraryDeleteStudySetsPermanently(ids: ids)
            }
            confirmedHandler?()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.lg) {
            HStack(alignment: .top, spacing: AexusTokens.Spacing.md) {
                ZStack {
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .fill(palette.statusDanger.withOpacity(palette.isDark ? 0.22 : 0.12).color)
                        .frame(width: 36, height: 36)
                    ReaderIcon(.libraryTrash, size: 18, lineWidth: 1.55)
                        .foregroundStyle(palette.statusDanger.color)
                }

                VStack(alignment: .leading, spacing: AexusTokens.Spacing.xs) {
                    Text(target.titleText)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText.color)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(target.messageText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText.color)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: AexusTokens.Spacing.sm) {
                Spacer(minLength: 0)

                Button("取消") {
                    onDismiss()
                }
                .buttonStyle(ReaderLibraryDialogButtonStyle(palette: palette, role: .secondary))
                .keyboardShortcut(.cancelAction)
                .readerLiveTestableControl(id: "reader.confirmDirectDelete.cancel", label: "取消") {
                    onDismiss()
                }
                .accessibilityIdentifier("reader.confirmDirectDelete.cancel")

                Button("直接删除") {
                    performDelete()
                }
                .buttonStyle(ReaderLibraryDialogButtonStyle(palette: palette, role: .destructive))
                .readerLiveTestableControl(id: "reader.confirmDirectDelete.confirm", label: "直接删除") {
                    performDelete()
                }
                .accessibilityIdentifier("reader.confirmDirectDelete.confirm")
            }
        }
        .readerModalSheetSurface(palette: palette, width: 420)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.confirmDirectDelete.sheet")
    }
}
