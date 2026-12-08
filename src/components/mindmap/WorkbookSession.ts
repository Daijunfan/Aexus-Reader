import { api } from "../../api/tauri";
import type { Workbook } from "../../types/aexus";

interface Envelope { workbook: Workbook; revision: number }
interface SessionState {
  book: Workbook | null;
  revision: number;
  dirty: boolean;
  saving: boolean;
  error: string;
  conflict: Envelope | null;
}

const sessions = new Map<string, WorkbookSession>();
export function studySession(id: string) {
  let session = sessions.get(id);
  if (!session) {
    session = new WorkbookSession(id);
    sessions.set(id, session);
  }
  return session;
}

// SQLite JSON and Tauri's Rust maps can serialize identical records in different key orders.
function sameRecord(left: unknown, right: unknown): boolean {
  const pending: [unknown, unknown][] = [[left, right]];
  while (pending.length) {
    const [a, b] = pending.pop()!;
    if (a === b) continue;
    if (a === null || b === null || typeof a !== "object" || typeof b !== "object") return false;
    if (Array.isArray(a) !== Array.isArray(b)) return false;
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

export class WorkbookSession {
  private state: SessionState = {book:null, revision:0, dirty:false, saving:false, error:"", conflict:null};
  private readonly listeners = new Set<() => void>();
  private tail: Promise<void> = Promise.resolve();
  private pendingOperations = 0;
  private reading: Promise<boolean> | null = null;
  private scheduled?: ReturnType<typeof setTimeout>;
  private base: Workbook | null = null;
  private epoch = 0;

  constructor(readonly id: string) {}

  snapshot = () => this.state;
  lastSaved = () => this.base;
  subscribe = (listener: () => void) => {
    this.listeners.add(listener);
    return () => { this.listeners.delete(listener); };
  };

  private update(patch: Partial<SessionState>) {
    this.state = {...this.state, ...patch};
    for (const listener of this.listeners) listener();
  }

  // All loads, saves and conflict resolutions for this study share one serialization queue.
  private enqueue<T>(operation: () => Promise<T>): Promise<T> {
    // Count work as soon as it is requested, including work waiting behind an active read.
    this.pendingOperations++;
    const result = this.tail.then(operation).finally(() => { this.pendingOperations--; });
    this.tail = result.then(() => undefined, () => undefined);
    return result;
  }

  private cancelAutosave() {
    clearTimeout(this.scheduled);
    this.scheduled = undefined;
  }

  setBook = (book: Workbook) => {
    this.epoch++;
    this.update({book, dirty:true});
    this.cancelAutosave();
    if (!this.state.conflict && !this.state.error) this.scheduled = setTimeout(() => void this.flush(), 100);
  };

  flush = (): Promise<boolean> => {
    this.cancelAutosave();
    return this.enqueue(() => this.savePending());
  };

  // Live commands acquire one clean snapshot. A replacement is staged outside session state until
  // SQLite accepts its revision, so a rejected command never enters the editor's undo history.
  applyReplacement = (expected: Workbook, next: Workbook, revision: number): Promise<boolean> => this.enqueue(async () => {
    const current = this.state;
    if (current.book !== expected || current.revision !== revision || current.dirty || current.conflict) return false;
    const epoch = this.epoch;
    this.update({saving:true, error:""});
    try {
      let saved: number;
      try {
        saved = await api.saveStudyWorkbook(this.id, next, revision);
      } catch (reason) {
        const error = String(reason);
        const remote = await api.getStudyWorkbook(this.id).catch(() => null);
        // A definite CAS rejection cannot be our own write, even if another client wrote the
        // same contents. Only recover a lost acknowledgement for this exact next revision.
        const rejected = /revision conflict/i.test(error);
        if (!rejected && remote?.revision === revision + 1 && sameRecord(next, remote.workbook)) {
          saved = remote.revision;
        } else {
          const conflict = remote && remote.revision !== revision ? remote : null;
          if (conflict) this.cancelAutosave();
          this.update({error, conflict});
          return false;
        }
      }
      if (this.epoch !== epoch || this.state.book !== expected || this.state.dirty) {
        // A queued autosave must never replay a draft derived from the previous base over next.
        this.cancelAutosave();
        this.update({dirty:true, conflict:{workbook:next, revision:saved}, error:"workbook-revision-conflict"});
        return false;
      }
      this.epoch++;
      this.base = next;
      this.update({book:next, revision:saved, dirty:false, conflict:null, error:""});
      return true;
    } finally {
      this.update({saving:false});
    }
  });

  private async savePending(): Promise<boolean> {
    if (this.state.conflict) return false;
    if (!this.state.dirty || !this.state.book) return this.state.book !== null;
    this.update({saving:true, error:""});
    try {
      while (this.state.dirty && this.state.book) {
        const book = this.state.book, epoch = this.epoch, baseRevision = this.state.revision;
        let revision: number;
        try {
          revision = await api.saveStudyWorkbook(this.id, book, baseRevision);
        } catch (reason) {
          // The server may have committed the workbook just before a lost reply.
          const remote = await api.getStudyWorkbook(this.id).catch(() => null);
          if (remote && remote.revision !== baseRevision && sameRecord(book, remote.workbook)) {
            revision = remote.revision;
          } else {
            this.update({error:String(reason), conflict:remote && remote.revision !== baseRevision ? remote : null});
            return false;
          }
        }
        this.base = book;
        this.update({revision, dirty:this.epoch !== epoch});
      }
      return true;
    } finally {
      this.update({saving:false});
    }
  }

  // The layout CLI has already committed its own transaction. This path may only read
  // that transaction; an autosave, pending input or another queued operation wins.
  refreshLayout = async (canAdopt: () => boolean): Promise<Envelope> => {
    const initial = this.state;
    const {book, revision} = initial;
    const epoch = this.epoch;
    if (!book) throw new Error("Layout reload requires a loaded workbook");
    const assertIdle = (expectedOperations: number) => {
      if (!canAdopt()) throw new Error("Layout reload cancelled because the editor is busy, changed or no longer active");
      if (this.epoch !== epoch || this.state !== initial || this.state.book !== book || this.state.revision !== revision) {
        throw new Error("Workbook changed during layout reload");
      }
      if (this.state.conflict) throw new Error("Resolve the workbook revision conflict before reloading its layout");
      if (this.state.dirty || this.state.saving || this.scheduled !== undefined) {
        throw new Error("Layout reload deferred because the workbook has pending edits or a save");
      }
      if (this.reading !== null || this.pendingOperations !== expectedOperations) {
        throw new Error("Layout reload deferred because another workbook operation is active or queued");
      }
    };
    assertIdle(0);
    return this.enqueue(async () => {
      assertIdle(1);
      let remote: Envelope;
      try {
        remote = await api.getStudyWorkbook(this.id);
      } catch (reason) {
        assertIdle(1);
        throw new Error("Unable to read the committed workbook for layout reload: " + String(reason));
      }
      assertIdle(1);
      if (!Number.isSafeInteger(remote.revision) || remote.revision < revision) {
        throw new Error("Layout reload received a stale or invalid workbook revision");
      }
      if (remote.revision === revision) return {workbook:book, revision};
      this.epoch++;
      this.base = remote.workbook;
      this.update({book:remote.workbook, revision:remote.revision, error:""});
      // Subscribers can synchronously edit the newly adopted book while being notified.
      if (this.state.book !== remote.workbook || this.state.dirty || this.state.revision !== remote.revision) {
        throw new Error("Workbook changed while publishing the refreshed layout");
      }
      return remote;
    });
  };

  load = (): Promise<boolean> => {
    if (this.reading) return this.reading;
    const pending = this.enqueue(async () => {
      if (this.state.conflict || (this.state.dirty && !await this.savePending())) return false;
      const epoch = this.epoch;
      try {
        const remote = await api.getStudyWorkbook(this.id);
        if (epoch !== this.epoch || this.state.dirty) {
          if (remote.revision !== this.state.revision) {
            this.update({conflict:remote, error:"workbook-revision-conflict"});
            return false;
          }
          return true;
        }
        this.base = remote.workbook;
        this.update({book:remote.workbook, revision:remote.revision, error:"", conflict:null});
        return true;
      } catch (reason) {
        this.update({error:String(reason)});
        return false;
      }
    });
    this.reading = pending;
    const cleanup = () => { if (this.reading === pending) this.reading = null; };
    void pending.then(cleanup, cleanup);
    return pending;
  };

  // A native Save dialog can stay open while a different surface edits this same study.
  // Only discard the exact draft that was successfully written to the user's chosen file.
  restoreRemoteAfterBackup = (backedUp: Workbook, conflict: Envelope): Promise<boolean> => this.enqueue(async () => {
    const epoch = this.epoch;
    if (this.state.book !== backedUp || this.state.conflict !== conflict) return false;
    try {
      const latest = await api.getStudyWorkbook(this.id);
      if (epoch !== this.epoch || this.state.book !== backedUp || this.state.conflict !== conflict) return false;
      this.epoch++;
      this.base = latest.workbook;
      this.update({book:latest.workbook, revision:latest.revision, conflict:null, error:"", dirty:false});
      return true;
    } catch (reason) {
      this.update({error:String(reason)});
      return false;
    }
  });
}
