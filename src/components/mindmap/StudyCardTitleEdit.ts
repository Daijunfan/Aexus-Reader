import type { Topic, Workbook } from "../../types/aexus";
import type { StudyHistoryEdit, StudyNativeTitleExpectation } from "../../types/studyHistory";
import type { WorkbookReplacementReceipt } from "./WorkbookSession";

export interface StudyCardTitleSource {
  studySetID: string;
  sheetID: string;
  topicID: string;
  expectedTitle: string;
}
export interface StudyCardTitleOptions {
  ownsSource: () => boolean;
  signal?: AbortSignal;
}
export type StudyCardTitleReceipt =
  | { committed: false }
  | { committed: true; adopted: boolean; revision: number; title: string; changed: boolean };
export interface StudyCardTitleSession {
  /** Optional input time is a nondecreasing timestamp from this window's performance.now(). */
  update(expectedTitle: string, nextTitle: string, requestedAt?: number): Promise<StudyCardTitleReceipt>;
  finish(): Promise<StudyCardTitleReceipt>;
  dispose(): void;
}
export interface StudyCardTitleOwnerSnapshot {
  book: Workbook;
  revision: number | null;
  generation: number;
  ownerKey: string;
  studySetID: string | null;
  dbPath: string | null;
}
export interface StudyCardTitlePreparation {
  source: Workbook;
  workbook: Workbook;
  revision: number;
  generation: number;
}
export type StudyCardTitleEdit = Extract<StudyHistoryEdit, {kind: "cardTitle"}>;
export interface StudyCardTitleEditOwner {
  read(): StudyCardTitleOwnerSnapshot;
  host(): HTMLElement | null;
  active(): boolean;
  /** Only the captured source or its owned storage publication may finish preparation. */
  prepare(): Promise<StudyCardTitlePreparation | null>;
  apply(
    before: Workbook, edit: StudyCardTitleEdit, revision: number,
    canCommit: () => boolean, canAdopt: (canonical: Workbook) => boolean, group: symbol,
  ): Promise<WorkbookReplacementReceipt>;
  finish(group: symbol): void;
}

const nodeDetailsKey = "aexus.margin.nodeDetails";
function nativeNodeID(topic: Topic): string {
  const legacy = topic.extras["aexus.margin.legacyNodeID"];
  return typeof legacy === "string" ? legacy : topic.id;
}
const own = (value: object, key: string) => Object.prototype.hasOwnProperty.call(value, key);
const record = (value: unknown): Record<string, unknown> | null =>
  value !== null && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : null;
type TitleAddress = Pick<StudyCardTitleSource, "sheetID" | "topicID">;
interface PathEntry { topic: Topic; index: number; parent: PathEntry | null }
export interface StudyCardTitleBaseline {
  readonly sheetIndex: number;
  /** The first index addresses [root, ...floating]; remaining indices address children. */
  readonly path: readonly number[];
  readonly topic: Topic;
  readonly title: string;
  readonly expectedNative: StudyNativeTitleExpectation | null;
  readonly details: unknown;
  readonly hasLegacyTitle: boolean;
  readonly legacyTitle: unknown;
}

/** Capture the canonical topic once; guards subsequently follow only its ancestor path. */
export function captureStudyCardTitle(book: Workbook, source: TitleAddress): StudyCardTitleBaseline | null {
  const sheetIndex = book.sheets.findIndex(sheet => sheet.id === source.sheetID), sheet = book.sheets[sheetIndex];
  if (!sheet || book.sheets.some((value, index) => index !== sheetIndex && value.id === source.sheetID)) return null;
  const pending: PathEntry[] = [sheet.root, ...sheet.floating].map((topic, index) => ({topic, index, parent: null}));
  const seen = new Set<string>();
  let found: PathEntry | null = null;
  while (pending.length) {
    const entry = pending.pop();
    if (!entry || seen.has(entry.topic.id)) return null;
    seen.add(entry.topic.id);
    if (entry.topic.id === source.topicID) found = entry;
    for (let index = entry.topic.children.length - 1; index >= 0; index--)
      pending.push({topic: entry.topic.children[index], index, parent: entry});
  }
  if (!found) return null;
  const path: number[] = [];
  for (let entry: PathEntry | null = found; entry; entry = entry.parent) path.push(entry.index);
  const topic = found.topic, hasDetails = own(topic.extras, nodeDetailsKey);
  const details = hasDetails ? record(topic.extras[nodeDetailsKey]) : null;
  if (hasDetails && !details) return null;
  return {
    sheetIndex, path: path.reverse(), topic, title: topic.title,
    // The native row may have a different title from the workbook projection.
    expectedNative: details ? {
      nodeId: nativeNodeID(topic), title: typeof details.title === "string" ? details.title : topic.title,
    } : null,
    details, hasLegacyTitle: details !== null && own(details, "title"), legacyTitle: details?.title,
  };
}

export function matchesStudyCardTitle(book: Workbook, source: TitleAddress, baseline: StudyCardTitleBaseline): boolean {
  const sheet = book.sheets[baseline.sheetIndex], rootIndex = baseline.path[0];
  if (!sheet || sheet.id !== source.sheetID || rootIndex === undefined) return false;
  let topic = rootIndex === 0 ? sheet.root : sheet.floating[rootIndex - 1];
  if (!topic) return false;
  for (let depth = 1; depth < baseline.path.length; depth++) {
    topic = topic.children[baseline.path[depth]];
    if (!topic) return false;
  }
  if (topic.id !== source.topicID || topic !== baseline.topic || topic.title !== baseline.title) return false;
  if (!baseline.expectedNative) return !own(topic.extras, nodeDetailsKey);
  const details = record(topic.extras[nodeDetailsKey]);
  return own(topic.extras, nodeDetailsKey) && nativeNodeID(topic) === baseline.expectedNative.nodeId &&
    details !== null && details === baseline.details && own(details, "title") === baseline.hasLegacyTitle &&
    Object.is(details.title, baseline.legacyTitle);
}
