import type { StudySet, Workbook } from "./aexus";
import type { MindMapLayoutStyle } from "./studyActions";
import type { StudyWorkbookEnvelope } from "./studyWorkbook";

// Opaque handles issued by Core. A token always names one particular history endpoint.
export type StudyHistoryScope = string;
export type StudyHistoryToken = string;
export type HistoryDirection = "undo" | "redo";

export interface StudyNativeTitleExpectation {
  nodeId: string;
  title: string;
}

export type StudyHistoryEdit =
  | {
      kind: "cardTitle";
      sheetId: string;
      topicId: string;
      expectedTitle: string;
      expectedNative: StudyNativeTitleExpectation | null;
      nextTitle: string;
    }
  | { kind: "workbook"; source: Workbook; workbook: Workbook; historyGroupId: string }
  | { kind: "layout"; expectedStyle: MindMapLayoutStyle; style: MindMapLayoutStyle }
  | { kind: "setActiveSheet"; sheetId: string };

export interface StudyHistoryCommit {
  token: StudyHistoryToken;
  coalesced: boolean;
}

export interface RecordedWorkbookCommit extends StudyWorkbookEnvelope {
  /** Only layout saves and their replays return a Study. Null leaves the current Study alone. */
  study: StudySet | null;
  history: StudyHistoryCommit | null;
}

export type StudyHistoryFailure = (
  | { code: "expired" | "capacityExceeded" | "scopeMismatch" | "superseded" }
  | { code: "revisionConflict"; expected: number; actual: number }
  | { code: "rowConflict"; table: string; key: string }
  | { code: "invalidEdit" | "storage"; message: string }
  | { code: "executionFailed" }
) & { displayMessage?: string };
