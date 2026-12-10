import { useState } from "react";
import { api } from "../../api/tauri";
import { TocEditError } from "../../api/toc";
import { useText } from "../../store/i18n";
import type { AexusDocument, TocItem } from "../../types/aexus";
import type { TocEditResult } from "../../types/toc";
import type { ReaderSelectionOwner } from "./readerSelection";
import type { ReaderTocState } from "./readerToc";
import { applyReaderTocEdit, type ReaderTocEdit } from "./readerTocTree";

interface Options {
  document: AexusDocument;
  scopeKey: string;
  owner: ReaderSelectionOwner;
  toc: ReaderTocState;
  beforeWrite: () => Promise<void>;
  exclusive: (action: () => Promise<void>) => Promise<void>;
  publish: (document: AexusDocument) => void;
  report: (reason: unknown) => void;
}
export interface ReaderTocEditing {
  error: string;
  insert: (title: string, pageIndex: number, announceFailure?: boolean) => Promise<boolean>;
  reset: () => Promise<boolean>;
  apply: (edit: ReaderTocEdit, expectedItems: TocItem[]) => Promise<boolean>;
}

function sameSource(left: AexusDocument, right: AexusDocument): boolean {
  return left.id === right.id && left.format === right.format && left.filePath === right.filePath && left.fileSize === right.fileSize
    && JSON.stringify(left.virtualPDF?.pages ?? null) === JSON.stringify(right.virtualPDF?.pages ?? null);
}

/** Own reader UI publication; the core snapshot retains all document and TOC write guards. */
export function useReaderTocEditing({ document, scopeKey, owner, toc, beforeWrite, exclusive, publish, report }: Options): ReaderTocEditing {
  const t = useText();
  const [failure, setFailure] = useState<{ scope: string; message: string } | null>(null);
  async function write(action: (current: AexusDocument, isCurrent: () => boolean) => Promise<TocEditResult>, announceFailure = false): Promise<boolean> {
    let saved = false;
    await exclusive(async () => {
      const token = owner.capture(), isCurrent = () => owner.isScopeCurrent(token);
      setFailure(null);
      try {
        // Position writes advance document.updatedAt, so the edit baseline must follow their settlement.
        await beforeWrite();
        if (!isCurrent()) return;
        const current = (await api.listDocuments()).find(value => value.id === document.id && !value.isTrashed);
        if (!isCurrent()) return;
        if (!current || !sameSource(document, current)) throw new TocEditError("conflict", t("文档来源已改变，请重新载入后编辑目录。", "The document source changed. Reload before editing contents."));
        const result = await action(current, isCurrent);
        if (!isCurrent()) return;
        publish(result.document); toc.accept(result); saved = true;
      } catch (reason) {
        if (!isCurrent() || reason instanceof DOMException && reason.name === "AbortError") return;
        const detail = reason instanceof Error ? reason.message : String(reason);
        const message = reason instanceof TocEditError
          ? (reason.reason === "conflict"
            ? t("目录已改变，输入和选择已保留。请核对最新目录后重试。", "Contents changed. Your input and selection are preserved; review the current chapters before retrying.")
            : t("目录编辑快照已失效，输入和选择已保留。请重新读取后重试。", "The edit snapshot expired. Your input and selection are preserved; reload before retrying.")) + "\n" + detail
          : detail;
        setFailure({ scope: scopeKey, message }); toc.retry();
        if (announceFailure) report(message);
      }
    });
    return saved;
  }
  return {
    error: failure?.scope === scopeKey ? failure.message : "",
    insert: (title, pageIndex, announceFailure) => write(current => api.insertTocItem(current.id, current.updatedAt, title, pageIndex), announceFailure),
    reset: () => write(current => api.resetToc(current.id, current.updatedAt)),
    apply: (edit, expectedItems) => write(async (current, isCurrent) => {
      const snapshot = await api.getTocEditSnapshot(current.id);
      try {
        if (!isCurrent()) throw new DOMException("Reader closed", "AbortError");
        if (!sameSource(current, snapshot.document) || JSON.stringify(snapshot.items) !== JSON.stringify(expectedItems))
          throw new TocEditError("conflict", t("已显示的目录与当前快照不同；未写入任何修改。", "The displayed tree differs from the current snapshot; no changes were written."));
        const items = applyReaderTocEdit(snapshot.items, edit);
        if (!isCurrent()) throw new DOMException("Reader closed", "AbortError");
        return await api.replaceTocItems(snapshot.snapshotId, items);
      } finally {
        // Late captures and abandoned edits release their lease; expiry bounds cleanup after host shutdown.
        await api.releaseTocSnapshot(snapshot.snapshotId).catch(() => {});
      }
    }),
  };
}
