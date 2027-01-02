import type { HistoryDirection, StudyHistoryCommit, StudyHistoryEdit, StudyHistoryToken } from "../../types/studyHistory";

export type StudyHistoryLabel = readonly [zh: string, en: string];

interface HistoryHead {
  readonly key: symbol;
  readonly label: StudyHistoryLabel;
  readonly cardTitle?: Pick<Extract<StudyHistoryEdit, {kind:"cardTitle"}>, "kind" | "sheetId" | "topicId">;
}

export interface HistoryIntent extends HistoryHead {
  readonly group: symbol;
}

export interface StudyHistorySummary {
  readonly undoCount: number;
  readonly redoCount: number;
  readonly undo: HistoryHead | null;
  readonly redo: HistoryHead | null;
}

export interface HistoryRestorePlan {
  readonly direction: HistoryDirection;
  readonly key: symbol;
  readonly token: StudyHistoryToken;
}

interface Entry extends HistoryHead {
  readonly group: symbol | null;
  readonly historyGroupId: string;
  readonly token: StudyHistoryToken;
  readonly hidden: boolean;
}

export interface SavePlan {
  readonly historyGroupId: string;
  readonly coalesceWith: StudyHistoryToken | null;
}

// Matches graph_history/store.rs. Only adopted entries count toward Core's limit.
const capacity = 40;

function head(entry?: HistoryHead): HistoryHead | null {
  return entry ? {key: entry.key, label: entry.label, cardTitle: entry.cardTitle} : null;
}

function canJoin(previous: Entry | HistoryIntent | undefined, intent: HistoryIntent): boolean {
  if (!previous || previous.group !== intent.group) return false;
  const a = previous.cardTitle, b = intent.cardTitle;
  return a && b ? a.sheetId === b.sheetId && a.topicId === b.topicId : !a && !b;
}

/**
 * One ledger per mounted Core scope. The session serializes commands, retains
 * workbook previews and calls adopt only after the committed models are in use.
 * Keep just the label and identity of each endpoint here, even for large imports.
 */
export class StudyHistoryLedger {
  private readonly past: Entry[] = [];
  private readonly future: Entry[] = [];
  private dispatched: (SavePlan & {key: symbol; group: symbol}) | null = null;
  private nextGroup = 1;

  snapshot(pending: readonly HistoryIntent[] = []): StudyHistorySummary {
    // Pending saves can advertise Undo immediately. The final job key survives
    // both a confirmed join and a split. A no-op never acquires the prior token.
    let count = this.past.length;
    let undo = head(this.past.at(-1));
    let previous: Entry | HistoryIntent | undefined = this.future.length ? undefined : this.past.at(-1);
    for (const job of pending) {
      const joins = canJoin(previous, job);
      if (!joins) count++;
      // A preview must never borrow a confirmed card title's draft exception.
      undo = {key: job.key, label: joins && undo ? undo.label : job.label};
      previous = job;
    }
    // A cancelled creation is still a real Core redo endpoint. Never skip it.
    let redoCount = 0;
    if (!pending.length) {
      for (let i = this.future.length - 1; i >= 0 && !this.future[i].hidden; i--) redoCount++;
    }
    return {
      undoCount: Math.min(capacity, count),
      redoCount,
      undo,
      redo: redoCount ? head(this.future.at(-1)) : null,
    };
  }

  planSave(intent: HistoryIntent, options?: { allowCoalesce?: boolean }): SavePlan {
    const allowCoalesce = options?.allowCoalesce !== false;
    const top = allowCoalesce && !this.future.length ? this.past.at(-1) : undefined;
    const previous = top && canJoin(top, intent) ? top : undefined;
    // A group ID is local to this scope. Only Core supplies history tokens.
    const plan = {
      historyGroupId: previous?.historyGroupId ?? String(this.nextGroup++),
      coalesceWith: previous?.token ?? null,
    };
    this.dispatched = {...plan, key: intent.key, group: intent.group};
    return plan;
  }

  cancelDispatched(): void {
    this.dispatched = null;
  }

  invalidatePastOnRebase(): void {
    this.past.length = 0;
    this.future.length = 0;
  }

  adoptSave(intent: HistoryIntent, history: StudyHistoryCommit | null): void {
    const plan = this.dispatched;
    if (!plan || plan.key !== intent.key || plan.group !== intent.group)
      throw new Error("The recorded save no longer belongs to this history request");
    if (history === null) {
      this.dispatched = null;
      return;
    }
    const top = this.past.at(-1);
    if (!history.token || history.token === plan.coalesceWith ||
        (history.coalesced && (!top || this.future.length || top.token !== plan.coalesceWith || !canJoin(top, intent))))
      throw new Error("The recorded save did not confirm the expected history endpoint");

    const entry: Entry = {
      key: intent.key, label: history.coalesced && top ? top.label : intent.label, group: intent.group,
      cardTitle: intent.cardTitle,
      historyGroupId: plan.historyGroupId, token: history.token, hidden: false,
    };
    if (history.coalesced) this.past.pop();
    this.past.push(entry);
    if (this.past.length > capacity) this.past.shift();
    this.future.length = 0;
    this.dispatched = null;
  }

  planRestore(direction: HistoryDirection, key: symbol): HistoryRestorePlan {
    const top = (direction === "undo" ? this.past : this.future).at(-1);
    if (!top || top.hidden || top.key !== key)
      throw new Error("The requested edit is no longer at the top of the history stack");
    return {direction, key, token: top.token};
  }

  adoptRestore(plan: HistoryRestorePlan, history: StudyHistoryCommit | null, hideRedo = false): void {
    const undo = plan.direction === "undo";
    const from = undo ? this.past : this.future, to = undo ? this.future : this.past;
    const top = from.at(-1);
    if (!top || top.hidden || top.key !== plan.key || top.token !== plan.token ||
        !history?.token || history.coalesced || history.token === plan.token || (hideRedo && !undo))
      throw new Error("The restored workbook does not match the requested history endpoint");

    // A round trip back to the same edit also invalidates earlier UI requests.
    from.pop();
    to.push({...top, key: Symbol(), group: null, token: history.token, hidden: hideRedo});
    this.dispatched = null;
  }
}
