import { invoke } from "@tauri-apps/api/core";
import type { AttachExcerptInput, CreateExcerptInput, CreateExcerptOutput, Excerpt } from "../types/aexus";
import type {
  HistoryDirection, RecordedWorkbookCommit, StudyHistoryEdit, StudyHistoryFailure,
  StudyHistoryScope, StudyHistoryToken,
} from "../types/studyHistory";

function isHistoryFailure(value: unknown): value is StudyHistoryFailure {
  if (!value || typeof value !== "object" || !("code" in value)) return false;
  if ("displayMessage" in value && typeof value.displayMessage !== "string") return false;
  switch (value.code) {
    case "expired":
    case "capacityExceeded":
    case "scopeMismatch":
    case "superseded":
    case "executionFailed":
      return true;
    case "revisionConflict":
      return "expected" in value && Number.isInteger(value.expected)
        && "actual" in value && Number.isInteger(value.actual);
    case "rowConflict":
      return "table" in value && typeof value.table === "string"
        && "key" in value && typeof value.key === "string";
    case "invalidEdit":
    case "storage":
      return "message" in value && typeof value.message === "string";
    default:
      return false;
  }
}

export class StudyHistoryError extends Error {
  readonly detail: StudyHistoryFailure | null;

  constructor(cause: unknown) {
    const detail = isHistoryFailure(cause) ? cause : null;
    const fallback = cause instanceof Error ? cause.message : typeof cause === "string" ? cause : null;
    const message = detail?.displayMessage ?? (detail && "message" in detail ? detail.message : fallback);
    super(message ?? detail?.code ?? "Study history IPC failed", { cause });
    this.name = "StudyHistoryError";
    this.detail = detail;
  }

  get code() {
    return this.detail?.code ?? "ipc";
  }
}

async function historyInvoke<T>(command: string, args: Record<string, unknown>): Promise<T> {
  try {
    return await invoke<T>(command, args);
  } catch (cause) {
    throw new StudyHistoryError(cause);
  }
}

type RecordedExcerptCommit = CreateExcerptOutput & { commit: RecordedWorkbookCommit | null };

export const studyHistoryApi = {
  openStudyHistory: (studySetId: string) =>
    historyInvoke<StudyHistoryScope>("open_study_history", { studySetId }),
  closeStudyHistory: (scope: StudyHistoryScope) =>
    historyInvoke<void>("close_study_history", { scope }),
  saveStudyWorkbookRecorded: (
    scope: StudyHistoryScope, edit: StudyHistoryEdit, expectedRevision: number,
    coalesceWith: StudyHistoryToken | null = null,
  ) =>
    historyInvoke<RecordedWorkbookCommit>("save_study_workbook_recorded", {
      scope, edit, expectedRevision, coalesceWith,
    }),
  restoreStudyHistory: (
    scope: StudyHistoryScope, token: StudyHistoryToken, direction: HistoryDirection, expectedRevision: number,
  ) =>
    historyInvoke<RecordedWorkbookCommit>("restore_study_history", {
      scope, token, direction, expectedRevision,
    }),
  createExcerptRecorded: (
    scope: StudyHistoryScope, expectedRevision: number, historyGroupId: string, input: CreateExcerptInput,
  ) => historyInvoke<RecordedExcerptCommit>("create_excerpt_recorded", {
    scope, expectedRevision, historyGroupId, input,
  }),
  attachExcerptToMapRecorded: (
    scope: StudyHistoryScope, expectedRevision: number, historyGroupId: string, input: AttachExcerptInput,
  ) => historyInvoke<RecordedExcerptCommit>("attach_excerpt_to_map_recorded", {
    scope, expectedRevision, historyGroupId, ...input,
  }),
  updateExcerptRecorded: (
    scope: StudyHistoryScope, expectedRevision: number, historyGroupId: string, excerpt: Excerpt, expected?: Excerpt | null,
  ) => historyInvoke<RecordedExcerptCommit>("update_excerpt_recorded", {
    scope, expectedRevision, historyGroupId, excerpt, expected: expected ?? null,
  }),
  mergeExcerptIntoTopicRecorded: (
    scope: StudyHistoryScope, expectedRevision: number, historyGroupId: string,
    excerptId: string, expectedUpdatedAt: number, targetTopicId: string,
  ) => historyInvoke<RecordedExcerptCommit>("merge_excerpt_into_topic_recorded", {
    scope, expectedRevision, historyGroupId, excerptId, expectedUpdatedAt, targetTopicId,
  }),
  appendStudyTopicCommentRecorded: (
    scope: StudyHistoryScope,
    expectedRevision: number,
    topicId: string,
    content: string,
    historyGroupId: string,
    sourceCardId?: string | null,
  ) =>
    historyInvoke<{ status: "added" | "duplicate"; commit: RecordedWorkbookCommit | null }>(
      "append_study_topic_comment_recorded",
      { scope, expectedRevision, topicId, content, historyGroupId, sourceCardId: sourceCardId ?? null },
    ),
};
