import type { StandaloneDocumentOwner } from "../../store/standaloneOwner";
import type { Sheet, Workbook } from "../../types/aexus";
import { useAexusStore } from "../../store/useAexusStore";
import { studySession, type WorkbookSession } from "./WorkbookSession";
import type { CodeLanguage } from "./LiveCodeEditor";

export interface Draft { text: string; language: CodeLanguage; base: Sheet }
type DraftOwner = StandaloneDocumentOwner | WorkbookSession;
const byOwner = new WeakMap<DraftOwner, Map<string, Draft>>();

export function documentDrafts(owner: StandaloneDocumentOwner | null, storage?: WorkbookSession): Map<string, Draft> {
  const key = owner ?? storage;
  if (!key) return new Map();
  let saved = byOwner.get(key);
  if (!saved) { saved = new Map(); byOwner.set(key, saved); }
  return saved;
}

// Legacy departure checks pass only the exact current Study workbook.
function currentStudy(book: Workbook): WorkbookSession | undefined {
  const route = useAexusStore.getState().route;
  if (route.kind !== "study") return;
  const session = studySession(route.studySetId);
  return session.snapshot().book === book ? session : undefined;
}

export function hasLiveCodeDraft(book: Workbook, owner: StandaloneDocumentOwner | null = null, storage?: WorkbookSession): boolean {
  const key = owner ?? storage ?? currentStudy(book);
  const saved = key && byOwner.get(key);
  return !!saved && book.sheets.some(sheet => saved.has(sheet.id));
}
