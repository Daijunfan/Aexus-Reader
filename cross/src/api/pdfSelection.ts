import { invoke } from "@tauri-apps/api/core";
import type { CodableRect } from "../types/aexus";

// These codes are the explicit string-rejection contract of pdf_selection/worker.rs.
// Localized descriptions are presentation text, never retry predicates.
const retryableCodes = {
  "[aexus.pdf-selection.busy] ": "busy",
  "[aexus.pdf-selection.queue-expired] ": "queueExpired",
} as const;

type RetryReason = typeof retryableCodes[keyof typeof retryableCodes];

export class RetryablePdfSelectionError extends Error {
  constructor(readonly reason: RetryReason, message: string) {
    super(message);
    this.name = "RetryablePdfSelectionError";
  }
}

export function isRetryablePdfSelectionError(error: unknown): error is RetryablePdfSelectionError {
  return error instanceof RetryablePdfSelectionError;
}

export async function loadPdfSelectionLines(
  documentId: string,
  pageIndex: number,
  rects: CodableRect[],
): Promise<CodableRect[][]> {
  try {
    return await invoke<CodableRect[][]>("get_pdf_selection_lines", { documentId, pageIndex, rects });
  } catch (error: unknown) {
    if (typeof error === "string") {
      for (const [prefix, reason] of Object.entries(retryableCodes)) {
        if (error.startsWith(prefix)) {
          throw new RetryablePdfSelectionError(reason, error.slice(prefix.length));
        }
      }
    }
    throw error;
  }
}
