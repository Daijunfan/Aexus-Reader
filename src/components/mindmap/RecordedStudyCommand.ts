import type { RecordedWorkbookCommit, StudyHistoryEdit } from "../../types/studyHistory";
import { useAexusStore } from "../../store/useAexusStore";
import type { Sheet, Topic } from "../../types/aexus";
import { entries } from "./workbookEditing";
import { captureRichTitleHistory, hasRichDraft } from "../study/StudyCardModel";
import { withIdleStudy } from "../study/StudyControls";
import type { RecordedStudyHost } from "./RecordedStudyHost";
import { isStudyLayoutStyle } from "./StudyMapAppearance";
import type { WorkbookSession } from "./WorkbookSession";

export type RecordedCommand =
  | {kind:"layout"; style:string}
  | {kind:"undo" | "redo"; cancelKey?:symbol; selection?:readonly string[]};

interface Owner {
  session: WorkbookSession;
  capture?: () => RecordedStudyHost | null;
  element: HTMLElement;
  current(): boolean;
  prepare(): Promise<boolean>;
  hasCodeDraft: boolean;
  revoke(): void;
  lock(): () => void;
  publish(commit: RecordedWorkbookCommit, notify: () => void): void;
  confirmed(commit: RecordedWorkbookCommit): boolean;
  sync(): void;
}

function layoutEdit(expectedStyle: string, style: string): Extract<StudyHistoryEdit, {kind:"layout"}> {
  if (!isStudyLayoutStyle(expectedStyle) || !isStudyLayoutStyle(style)) throw new Error("Unknown study map layout");
  return {kind:"layout", expectedStyle, style};
}

/** Capture both owners before preparing input. The Study queue must still own the job at adoption. */
export async function performRecordedCommand(owner: Owner, command: RecordedCommand): Promise<void> {
  const {session, element} = owner;
  const host = owner.capture?.(), owns = session.captureOwner();
  if (!host) throw new Error("The study editor is not ready");
  const layout = command.kind === "layout" ? layoutEdit(host.expectedStyle, command.style) : null;
  const entry = () => {
    const history = session.snapshot().history;
    return command.kind === "redo" ? history.redo : history.undo;
  };
  // A pending code burst becomes an entry during prepareHistory; ordinary entries are pinned now.
  let target = layout ? null : entry();
  const db = useAexusStore.getState().dbPath;
  const title = command.kind !== "layout" && !command.cancelKey && !owner.hasCodeDraft
    ? target?.cardTitle : undefined;
  const before = session.snapshot();
  let cached: {sheet:Sheet; topic:Topic | undefined} | undefined;
  const draftsIntact = title
    ? captureRichTitleHistory(db, session.id, title.topicId, () => {
        const sheet = session.snapshot().book?.sheets.find(item => item.id === title.sheetId);
        if (!sheet) return;
        if (!cached || cached.sheet !== sheet) {
          cached = {sheet, topic:entries(sheet).find(row => row.topic.id === title.topicId)?.topic};
        }
        return cached.topic;
      })
    : () => !hasRichDraft(db, session.id);
  const check = () => {
    if (!host.canAdopt() || !owns() || !element.isConnected || !owner.current() || !draftsIntact()) {
      throw new Error("This study changed or has an unfinished edit");
    }
  };
  // Only the confirmed title endpoint can coexist with a draft. Once dispatched,
  // performHistory owns the queue and verifies the commit's actual book and revision.
  const checkBeforeDispatch = () => {
    check();
    if (!title) return;
    const current = session.snapshot();
    if (!session.canRestoreTitleWithDraft() || current.book !== before.book ||
        current.revision !== before.revision || entry()?.key !== target?.key) {
      throw new Error("The card changed before its title could be restored");
    }
  };
  checkBeforeDispatch();
  if (!layout) owner.revoke();
  if (!await owner.prepare()) return;
  checkBeforeDispatch();
  if (owner.hasCodeDraft && !layout) target = entry();
  const operation = (() => {
    if (command.kind === "layout" && layout) return layout;
    if (command.kind === "layout" || !target || (command.cancelKey && command.cancelKey !== target.key)) {
      throw new Error("The requested history entry is not available");
    }
    return {kind:command.kind, key:target.key, hideRedo:command.cancelKey !== undefined};
  })();

  const unlock = owner.lock();
  const wasInert = element.inert;
  const previousFocus = document.activeElement instanceof HTMLElement && element.contains(document.activeElement)
    ? document.activeElement
    : null;
  element.inert = true;
  try {
    if (!await session.flush()) throw new Error(session.snapshot().error || "Cannot save the pending workbook edits");
    owner.sync();
    checkBeforeDispatch();
    await withIdleStudy(session.id, async checkQueue => {
      const verify = () => { checkQueue(); check(); };
      checkQueue();
      checkBeforeDispatch();
      await session.performHistory(operation, {
        check: verify,
        async adopt(commit, publish, checkSession) {
          const verifyBoth = () => { verify(); checkSession(); };
          verifyBoth();
          const adopted = await host.adopt(commit.study, () => owner.publish(commit, publish), verifyBoth);
          verifyBoth();
          return adopted && owner.confirmed(commit);
        },
      });
    });
  } finally {
    element.inert = wasInert;
    if (!wasInert && previousFocus && element.isConnected && (!document.activeElement || document.activeElement === document.body)) {
      const fallback = element.querySelector<HTMLElement>(".gs-canvas") ?? element;
      (previousFocus.isConnected && element.contains(previousFocus) ? previousFocus : fallback).focus({ preventScroll: true });
    }
    unlock();
  }
}
