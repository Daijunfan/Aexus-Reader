export interface FoldExportRequest {
  documentID: string;
  studySetID?: string | null;
  foldID?: string | null;
  outputPath: string;
  // Omission uses the domain default.
  scale?: number;
}

export interface FoldExportSummary {
  documentID: string;
  studySetID: string | null;
  foldID: string | null;
  outputPath: string;
  pageCount: number;
  pixelWidth: number | null;
  pixelHeight: number | null;
  byteSize: number;
  includedNoteCount: number;
}

export type FoldExportErrorKind =
  | "invalidRequest"
  | "unavailable"
  | "conflict"
  | "protectedPath"
  | "limitExceeded"
  | "cancelled"
  | "alreadyStarted"
  | "io"
  | "pdf";

export interface FoldExportFailure {
  kind: FoldExportErrorKind | "internal";
  message: string;
}

export type FoldExportPublication = "notPublished" | "unknown" | "committed";

export type FoldExportOutcome =
  | { status: "committed"; summary: FoldExportSummary }
  | { status: "cancelled" }
  | {
      status: "failed";
      error: FoldExportFailure;
      // A failed receipt does not by itself prove that no file was published.
      publication: FoldExportPublication;
    };

export interface FoldExportJob {
  jobId: string;
}

export type FoldExportCancelReply =
  | { status: "cancelRequested" }
  | { status: "tooLate" }
  | { status: "finished"; state: "committed" | "cancelled" | "failed" };

export type FoldJobErrorKind =
  | "busy"
  | "jobUnavailable"
  | "hostUnavailable"
  | "internal"
  | "ipc";
