import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { StudyHistoryScope } from "../../types/studyHistory";

/** One mounted editor generation. All open/close calls share the session's serial queue. */
export class WorkbookHistoryLease {
  private scope: StudyHistoryScope | null = null;
  private revoked = false;
  initialized = false;

  constructor(readonly ownerKey: string, private readonly dbPath: string, private readonly owns: () => boolean) {}

  active = () => !this.revoked && useAexusStore.getState().dbPath === this.dbPath && this.owns();

  revoke() {
    this.revoked = true;
  }

  async open(studyID: string): Promise<StudyHistoryScope> {
    if (!this.initialized || !this.active()) throw new Error("The study editor has not loaded its workbook.");
    if (this.scope === null) {
      const scope = await api.openStudyHistory(studyID);
      if (typeof scope !== "string" || !scope) throw new Error("The study returned no history scope.");
      this.scope = scope;
    }
    // Cleanup runs behind this operation, including an open that resolved after unmount.
    if (!this.active()) throw new Error("The study editor closed while opening its history.");
    return this.scope;
  }

  async close() {
    const scope = this.scope;
    this.scope = null;
    if (scope !== null) await api.closeStudyHistory(scope);
  }
}
