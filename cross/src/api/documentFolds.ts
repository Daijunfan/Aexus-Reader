import { invoke } from "@tauri-apps/api/core";
import type { AexusDocument, PdfReadingFold } from "../types/aexus";
import type { FoldEditErrorKind, FoldEditGuard, FoldSnapshot } from "../types/documentFolds";

export class FoldEditError extends Error {
  constructor(readonly kind: FoldEditErrorKind, message: string, cause?: unknown) {
    super(message, { cause });
    this.name = "FoldEditError";
  }
}

async function invokeFoldEdit<T>(command: string, args: Record<string, unknown>): Promise<T> {
  try {
    return await invoke<T>(command, args);
  } catch (cause) {
    let kind: FoldEditErrorKind = "ipc";
    let message = "折叠编辑请求失败";
    if (typeof cause === "string") {
      message = cause;
    } else if (
      typeof cause === "object" && cause !== null &&
      "message" in cause && typeof cause.message === "string"
    ) {
      message = cause.message;
      if (
        "kind" in cause &&
        (cause.kind === "conflict" || cause.kind === "operationFailed")
      ) {
        kind = cause.kind;
      }
    }
    throw new FoldEditError(kind, message, cause);
  }
}

export const documentFoldsApi = {
  getFoldEditSnapshot: (documentId: string, foldId: string) =>
    invokeFoldEdit<FoldSnapshot>("get_fold_edit_snapshot", { documentId, foldId }),
  upsertDocumentFold: (expected: FoldEditGuard, fold: PdfReadingFold) =>
    invokeFoldEdit<AexusDocument>("upsert_document_fold", { expected, fold }),
  removeDocumentFold: (expected: FoldEditGuard) =>
    invokeFoldEdit<AexusDocument>("remove_document_fold", { expected }),
};
