import { StudyHistoryError } from "../../api/studyHistory";
import type { Workbook } from "../../types/aexus";
import type { RecordedWorkbookCommit } from "../../types/studyHistory";

/** A separately retained receipt is evidence for recovery, never a replacement for UI adoption. */
export interface WorkbookInterruption {
  readonly reason: unknown;
  readonly commit: RecordedWorkbookCommit | null;
  readonly draft: Workbook;
}

export function rejectedByCore(reason:unknown):reason is StudyHistoryError {
  return reason instanceof StudyHistoryError && reason.detail !== null && reason.code !== "executionFailed";
}

// SQLite JSON and Tauri's Rust maps can serialize identical records in different key orders.
export function sameRecord(left: unknown, right: unknown): boolean {
  const pending: [unknown, unknown][] = [[left, right]];
  while (pending.length) {
    const [a, b] = pending.pop()!;
    if (a === b) continue;
    if (a === null || b === null || typeof a !== "object" || typeof b !== "object") return false;
    if (Array.isArray(a) !== Array.isArray(b)) return false;
    if (Array.isArray(a) && Array.isArray(b) && a.length !== b.length) return false;
    const one = a as Record<string, unknown>, two = b as Record<string, unknown>;
    const keys = Object.keys(one).filter(k => one[k] !== undefined);
    if (keys.length !== Object.keys(two).filter(k => two[k] !== undefined).length) return false;
    for (const k of keys) {
      if (!Object.prototype.hasOwnProperty.call(two, k)) return false;
      pending.push([one[k], two[k]]);
    }
  }
  return true;
}
