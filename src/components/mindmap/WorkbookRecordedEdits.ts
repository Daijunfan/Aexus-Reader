import { api } from "../../api/tauri";
import type { Workbook } from "../../types/aexus";
import type {
  HistoryDirection, RecordedWorkbookCommit, StudyHistoryEdit, StudyHistoryScope,
} from "../../types/studyHistory";
import type { HistoryIntent, SavePlan, StudyHistoryLabel, StudyHistoryLedger } from "./StudyHistoryLedger";

export type CardTitleEdit = Extract<StudyHistoryEdit, {kind:"cardTitle"}>;
export type HistoryOperation =
  | Extract<StudyHistoryEdit, {kind:"layout"}>
  | { kind:HistoryDirection; key:symbol; hideRedo?:boolean };
export interface HistoryGuard {
  check(): void;
  adopt(commit:RecordedWorkbookCommit, publish:()=>void, check:()=>void): Promise<boolean>;
}
export interface ReplacementOptions {
  label?: StudyHistoryLabel;
  group?: symbol;
  edit?: CardTitleEdit;
  /** Cancel an intent up to dispatch; once committed the session must still adopt the receipt. */
  canDispatch?: () => boolean;
}
export interface LocalEdit {
  label: StudyHistoryLabel;
  group?: symbol;
  activeSheetId?: string;
}

export function historyIntent(label:StudyHistoryLabel, group = Symbol()):HistoryIntent {
  return {key:Symbol(), label, group};
}

interface Job {
  readonly source: Workbook;
  readonly workbook: Workbook;
  readonly intent: HistoryIntent | null;
  readonly activeSheetId?: string;
  dispatched: boolean;
}

/** Only unconfirmed user previews live here. Never substitute a newer canonical for source. */
export class WorkbookRecordedEdits {
  private readonly jobs: Job[] = [];

  get head() { return this.jobs[0]; }
  get pending() { return this.jobs.length > 0; }
  get intents() { return this.jobs.flatMap(job => job.intent ? [job.intent] : []); }

  record(source:Workbook, workbook:Workbook, options:LocalEdit):symbol|null {
    const last = this.jobs.at(-1);
    const {label, group, activeSheetId} = options;
    if (activeSheetId !== undefined) {
      this.jobs.push({source, workbook, activeSheetId, intent:null, dispatched:false});
      return null;
    }
    if (group && last?.intent?.group === group && !last.dispatched && last.workbook === source) {
      this.jobs[this.jobs.length - 1] = {...last, workbook};
      return last.intent.key;
    }
    const intent = historyIntent(label, group);
    this.jobs.push({source, workbook, intent, dispatched:false});
    return intent.key;
  }

  cancel(key:symbol, current:Workbook|null):Workbook|null {
    const last = this.jobs.at(-1);
    if (!last || last.dispatched || last.intent?.key !== key || last.workbook !== current) return null;
    this.jobs.pop();
    return last.source;
  }

  confirm(job:Job, ledger:StudyHistoryLedger, commit:RecordedWorkbookCommit) {
    if (job !== this.head || !job.dispatched) throw new Error("The pending workbook edit changed.");
    if (job.intent) ledger.adoptSave(job.intent, commit.history);
    this.jobs.shift();
  }
}

/** A recorded request is always dispatched from a confirmed head, even for an old local preview. */
export function dispatchEdit(
  scope:StudyHistoryScope, ledger:StudyHistoryLedger, revision:number,
  job:Pick<Job,"source"|"workbook"|"intent"|"activeSheetId">, title?:CardTitleEdit,
  existingPlan?:SavePlan | null,
):Promise<RecordedWorkbookCommit> {
  if (!job.intent) {
    if (!job.activeSheetId) throw new Error("No active sheet was supplied.");
    return api.saveStudyWorkbookRecorded(scope, {kind:"setActiveSheet", sheetId:job.activeSheetId}, revision);
  }
  const {historyGroupId, coalesceWith} = existingPlan ?? ledger.planSave(job.intent);
  const edit:StudyHistoryEdit = title ?? {
    kind:"workbook", source:job.source, workbook:job.workbook, historyGroupId,
  };
  return api.saveStudyWorkbookRecorded(scope, edit, revision, coalesceWith);
}

export function verifyCommit(commit:RecordedWorkbookCommit, revision:number, kind:StudyHistoryEdit["kind"]|HistoryDirection) {
  const {history, workbook, study} = commit;
  const changed = commit.revision === revision + 1;
  const view = kind === "setActiveSheet";
  const restore = kind === "undo" || kind === "redo";
  if (!Number.isSafeInteger(commit.revision) || (!changed && commit.revision !== revision) ||
      !Array.isArray(workbook?.sheets) || !workbook.sheets.length ||
      (history !== null && (!history?.token || typeof history.token !== "string" || typeof history.coalesced !== "boolean")) ||
      (history !== null) !== (changed && !view) || (restore && !changed) ||
      (!restore && kind !== "layout" && study !== null) ||
      (kind === "layout" && !study) || (study !== null && !study?.id)) {
    throw new Error("The study history response could not be verified.");
  }
}

/** Resolve a pinned UI key exactly once, after the caller has drained its preview. */
export function planHistory(
  scope:StudyHistoryScope, ledger:StudyHistoryLedger, revision:number, op:HistoryOperation,
) {
  if (op.kind === "layout") {
    const intent = historyIntent(["更改导图布局", "Change Map Layout"]);
    ledger.planSave(intent);
    return {
      dispatch:() => api.saveStudyWorkbookRecorded(scope, op, revision, null),
      adopt:(commit:RecordedWorkbookCommit) => ledger.adoptSave(intent, commit.history),
    };
  }
  if (op.hideRedo && op.kind !== "undo") throw new Error("Only a creation undo can hide its redo.");
  const plan = ledger.planRestore(op.kind, op.key);
  return {
    dispatch:() => api.restoreStudyHistory(scope, plan.token, plan.direction, revision),
    adopt:(commit:RecordedWorkbookCommit) => ledger.adoptRestore(plan, commit.history, op.hideRedo),
  };
}
