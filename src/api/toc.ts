import { invoke } from "@tauri-apps/api/core";
import type { TocItem } from "../types/aexus";
import type { TocEditResult, TocEditSnapshot } from "../types/toc";

export type TocEditFailure = "conflict" | "snapshotUnavailable";

export class TocEditError extends Error {
  constructor(readonly reason: TocEditFailure, message: string) {
    super(message);
    this.name = "TocEditError";
  }
}

const errorPrefixes = [
  ["[aexus.toc.conflict]", "conflict"],
  ["[aexus.toc.snapshot-unavailable]", "snapshotUnavailable"],
] as const;

async function invokeTocEdit<T>(command: string, args: Record<string, unknown>): Promise<T> {
  try {
    return await invoke<T>(command, args);
  } catch (cause) {
    if (typeof cause === "string") {
      for (const [prefix, reason] of errorPrefixes) {
        if (cause.startsWith(prefix)) {
          throw new TocEditError(reason, cause.slice(prefix.length).trimStart());
        }
      }
    }
    throw cause;
  }
}

export const tocApi = {
  getTocEditSnapshot: (documentId: string) =>
    invokeTocEdit<TocEditSnapshot>("get_toc_edit_snapshot", { documentId }),
  replaceTocItems: (snapshotId: string, items: TocItem[]) =>
    invokeTocEdit<TocEditResult>("replace_toc_items", { snapshotId, items }),
  releaseTocSnapshot: (snapshotId: string) =>
    invokeTocEdit<void>("release_toc_snapshot", { snapshotId }),
  insertTocItem: (documentId: string, expectedUpdatedAt: number, title: string, pageIndex: number) =>
    invokeTocEdit<TocEditResult>("insert_toc_item", { documentId, expectedUpdatedAt, title, pageIndex }),
  resetToc: (documentId: string, expectedUpdatedAt: number) =>
    invokeTocEdit<TocEditResult>("reset_toc", { documentId, expectedUpdatedAt }),
};
