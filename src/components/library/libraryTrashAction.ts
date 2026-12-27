import { api } from "../../api/tauri";
import type { Entry } from "./LibrarySheet";

export interface TrashExecutionDeps {
  refreshLibrary: () => Promise<void>;
  clearSelection: () => void;
  showToast: (message: string) => void;
  t: (zh: string, en: string) => string;
}

export async function moveEntriesToTrash(entries: readonly Entry[], deps: TrashExecutionDeps): Promise<number> {
  const reversible = entries.filter(e => e.kind === "document" || e.kind === "study");
  if (!reversible.length) return 0;
  let moved = 0;
  try {
    for (const entry of reversible) {
      if (entry.kind === "document") await api.deleteDocument(entry.id, false);
      else await api.deleteStudySet(entry.id, false);
      moved++;
    }
  } finally {
    if (moved > 0) {
      await deps.refreshLibrary();
      deps.clearSelection();
    }
  }
  deps.showToast(
    moved === 1
      ? deps.t("已移入回收站", "Moved to Trash")
      : deps.t(`已将 ${moved} 项移入回收站`, `Moved ${moved} items to Trash`),
  );
  return moved;
}
