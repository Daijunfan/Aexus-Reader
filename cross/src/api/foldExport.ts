import { invoke } from "@tauri-apps/api/core";
import type {
  FoldExportCancelReply,
  FoldExportJob,
  FoldExportOutcome,
  FoldExportRequest,
  FoldJobErrorKind,
} from "../types/foldExport";

export class FoldJobError extends Error {
  constructor(readonly kind: FoldJobErrorKind, message: string, cause?: unknown) {
    super(message, { cause });
    this.name = "FoldJobError";
  }
}

async function invokeFoldJob<T>(command: string, args: Record<string, unknown>): Promise<T> {
  try {
    return await invoke<T>(command, args);
  } catch (cause) {
    let kind: FoldJobErrorKind = "ipc";
    let message = "折叠导出请求失败";
    if (typeof cause === "string") {
      message = cause;
    } else if (
      typeof cause === "object" && cause !== null &&
      "message" in cause && typeof cause.message === "string"
    ) {
      message = cause.message;
      if (
        "kind" in cause &&
        (cause.kind === "busy" || cause.kind === "jobUnavailable" ||
          cause.kind === "hostUnavailable" || cause.kind === "internal")
      ) {
        kind = cause.kind;
      }
    }
    throw new FoldJobError(kind, message, cause);
  }
}

export const foldExportApi = {
  startFoldExport: (request: FoldExportRequest) =>
    invokeFoldJob<FoldExportJob>("start_fold_export", { request }),
  waitFoldExport: (jobId: string) =>
    invokeFoldJob<FoldExportOutcome>("wait_fold_export", { jobId }),
  cancelFoldExport: (jobId: string) =>
    invokeFoldJob<FoldExportCancelReply>("cancel_fold_export", { jobId }),
};
