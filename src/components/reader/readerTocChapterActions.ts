import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, TocItem } from "../../types/aexus";
import { applyReaderFoldEdit, captureReaderFoldEdit } from "./readerFoldEditing";
import type { ReaderSelectionOwner } from "./readerSelection";
import type { ReaderTocState } from "./readerToc";
import { readerTocChapters } from "./readerTocChapters";
import type { SourcePageSelection } from "./virtualPageOrder";

export interface ReaderTocChapterActions {
  reorganize: (id: string, expectedItems: TocItem[]) => Promise<boolean>;
  toggleFold: (id: string, expectedItems: TocItem[]) => Promise<boolean>;
}
interface Options {
  document: AexusDocument;
  toc: ReaderTocState;
  owner: ReaderSelectionOwner;
  beforeWrite: () => Promise<void>;
  exclusive: (action: () => Promise<void>) => Promise<void>;
  publish: (document: AexusDocument) => void;
  openReorganization: (selection: SourcePageSelection) => void;
  report: (reason: unknown) => void;
}
function sameSource(left: AexusDocument, right: AexusDocument): boolean {
  return left.id === right.id && left.format === right.format && left.filePath === right.filePath
    && left.fileSize === right.fileSize && left.pageCount === right.pageCount
    && JSON.stringify(left.virtualPDF?.pages ?? null) === JSON.stringify(right.virtualPDF?.pages ?? null);
}

/** Chapter actions share the effective tree, document queue, and committed reader source owner. */
export function useReaderTocChapterActions({ document, toc, owner, beforeWrite, exclusive, publish, openReorganization, report }: Options): ReaderTocChapterActions {
  const t = useText(), dbPath = useAexusStore(state => state.dbPath);
  async function run(id: string, expectedItems: TocItem[], fold: boolean): Promise<boolean> {
    if (document.format !== "pdf" || toc.status !== "ready") return false;
    const token = owner.capture(), isCurrent = () => useAexusStore.getState().dbPath === dbPath && owner.isScopeCurrent(token);
    const signature = JSON.stringify(expectedItems), priorFold = document.pdfReadingFolds?.find(value => value.chapterID === id);
    let applied = false;
    await exclusive(async () => {
      try {
        if (signature !== JSON.stringify(toc.items)) throw new Error(t("目录已改变，请重新打开章节菜单。", "Contents changed. Open the chapter menu again."));
        await beforeWrite();
        if (!isCurrent()) return;
        const current = (await api.listDocuments()).find(value => value.id === document.id && !value.isTrashed);
        if (!isCurrent()) return;
        if (!current || !sameSource(document, current)) throw new Error(t("文档来源已改变，请重新载入。", "The document source changed. Reload the reader."));
        const snapshot = fold ? await captureReaderFoldEdit(current, priorFold?.id ?? crypto.randomUUID(), priorFold, isCurrent) : null;
        const source = snapshot?.document ?? current;
        const items = await api.getEffectiveToc(source.id);
        if (!isCurrent()) return;
        if (JSON.stringify(items) !== signature) {
          toc.retry();
          throw new Error(t("目录已改变，未执行章节操作。请核对最新目录后重试。", "Contents changed; the chapter action was not applied. Review the latest tree and retry."));
        }
        const chapter = readerTocChapters(items, source.virtualPDF?.pages.length ?? source.pageCount).get(id);
        if (!chapter) throw new Error(t("此章节没有有效的书页范围。", "This chapter has no valid page range."));
        if (!snapshot) {
          openReorganization({ documentID: source.id, firstPage: chapter.firstPage, lastPage: chapter.lastPage, kind: "contents" });
          applied = true; return;
        }
        // Validate the displayed effective tree after capture, then consume this same fold guard.
        const updated = await applyReaderFoldEdit(snapshot, priorFold ? null : {
          id: snapshot.expected.foldID, title: chapter.item.title, chapterID: id, collapsed: true,
          bands: Array.from({ length: chapter.lastPage - chapter.firstPage + 1 }, (_, index) => ({ pageIndex: chapter.firstPage + index, from: 0, to: 1 })),
        }, isCurrent);
        // An accepted write remains real; only its original reader may publish local state.
        applied = true;
        if (isCurrent()) publish(updated);
      } catch (reason) {
        if (isCurrent() && !(reason instanceof DOMException && reason.name === "AbortError")) report(reason);
      }
    });
    return applied;
  }
  return { reorganize: (id, items) => run(id, items, false), toggleFold: (id, items) => run(id, items, true) };
}
