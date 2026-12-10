import type { Boundary, Sheet, TaskInfo, Topic, Workbook } from "../../types/aexus";
import { entries, topicReferences } from "./workbookEditing";
import { imageReplacementExtras } from "./TopicImageMetadata";
import { topicTaskProgressState } from "./TopicTaskProgress";

export type TopicDetailsTab = "notes" | "markers" | "links" | "task" | "media" | "boundaries";
export interface TopicDetailsSource { sheetID: string; topicID: string }
export interface TopicDetailsDraft {
  source: TopicDetailsSource;
  originalTopic: Topic;
  topic: Topic;
  originalBoundaries: Boundary[];
  boundaries: Boundary[];
  labelsText: string;
  taskProgressWasEdited: boolean;
  taskWasRemoved: boolean;
  imageWasEdited: boolean;
  imageIntrinsicSize: { width: number; height: number } | null;
  backlink: boolean;
  revealTopicID: string | null;
}

type Fields = Record<string, unknown>;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const emptyTask = (): TaskInfo => ({ progress: 0, assignee: "" });
const record = (value: unknown): Fields | null =>
  value !== null && typeof value === "object" && !Array.isArray(value) ? value as Fields : null;

function equalValue(first: unknown, second: unknown): boolean {
  if (Object.is(first, second)) return true;
  if (Array.isArray(first) || Array.isArray(second)) {
    return Array.isArray(first) && Array.isArray(second) && first.length === second.length
      && first.every((value, index) => equalValue(value, second[index]));
  }
  const left = record(first), right = record(second);
  if (!left || !right) return false;
  const keys = Object.keys(left);
  return keys.length === Object.keys(right).length
    && keys.every(key => Object.hasOwn(right, key) && equalValue(left[key], right[key]));
}

function sameTask(first: TaskInfo | null | undefined, second: TaskInfo | null | undefined): boolean {
  if (!first || !second) return first == null && second == null;
  return (first.start ?? null) === (second.start ?? null) && (first.due ?? null) === (second.due ?? null)
    && first.progress === second.progress && first.assignee === second.assignee;
}

function sourceTopic(book: Workbook, source: TopicDetailsSource): { sheet: Sheet; topic: Topic; index: number } | null {
  const index = book.sheets.findIndex(sheet => sheet.id === source.sheetID);
  const sheet = book.sheets[index];
  if (!sheet) return null;
  const topic = entries(sheet).find(row => row.topic.id === source.topicID)?.topic;
  return topic ? { sheet, topic, index } : null;
}

export function topicDetailsTaskProgress(topic: Topic): number | null {
  const total = topicTaskProgressState([topic]).summaries.get(topic.id);
  return total?.count ? Math.floor(total.total / total.count) : null;
}

export function normalizeTopicDetailsLabels(value: string): string[] {
  const seen = new Set<string>();
  return value.split(/[,，;；\r\n\u000b\u000c\u0085\u2028\u2029]/).flatMap(part => {
    const label = part.trim();
    if (!label || seen.has(label)) return [];
    seen.add(label); return [label];
  });
}

/** Existing canonical identities win; unresolved native UUIDs still identify an unavailable link. */
export function resolveTopicDetailsLink(book: Workbook, value: string): string | null {
  const link = value.trim();
  if (!link.toLowerCase().startsWith("xmind:#")) return null;
  let identifier = link.slice(7);
  try { identifier = decodeURIComponent(identifier); } catch { /* Keep the literal imported reference. */ }
  const topics = book.sheets.flatMap(sheet => entries(sheet).map(row => row.topic));
  const canonical = topics.find(topic => topic.id === identifier
    || uuid.test(identifier) && uuid.test(topic.id) && topic.id.toLowerCase() === identifier.toLowerCase());
  if (canonical) return canonical.id;
  const foreign = topics.find(topic => topic.foreignID === identifier);
  return foreign?.id ?? (uuid.test(identifier) ? identifier.toLowerCase() : null);
}

function intrinsicSize(topic: Topic): TopicDetailsDraft["imageIntrinsicSize"] {
  const size = record(record(topic.extras.aexus)?.imageIntrinsicSize);
  const width = size?.width, height = size?.height;
  return typeof width === "number" && typeof height === "number"
    && Number.isFinite(width) && Number.isFinite(height) && width > 0 && height > 0 ? { width, height } : null;
}

export function createTopicDetailsDraft(book: Workbook, source: TopicDetailsSource, initialTab: TopicDetailsTab = "notes"): TopicDetailsDraft {
  const current = sourceTopic(book, source);
  if (!current) throw new Error("This topic is no longer in the workbook.");
  const references = topicReferences(entries(current.sheet));
  const originalTopic = structuredClone(current.topic), topic = structuredClone(originalTopic);
  const originalBoundaries = structuredClone(current.sheet.boundaries.filter(boundary =>
    boundary.topics.some(id => (references.get(id) ?? id) === current.topic.id)));
  if (!topic.task && initialTab === "task") topic.task = { ...emptyTask(), progress: topicDetailsTaskProgress(topic) ?? 0 };
  return {
    source: { ...source }, originalTopic, topic, originalBoundaries,
    boundaries: structuredClone(originalBoundaries), labelsText: originalTopic.labels.join(", "),
    taskProgressWasEdited: false, taskWasRemoved: false,
    imageWasEdited: false, imageIntrinsicSize: intrinsicSize(originalTopic),
    backlink: false, revealTopicID: null,
  };
}

function taskCandidate(live: TaskInfo | null | undefined, draft: TopicDetailsDraft): TaskInfo | null | undefined {
  if (draft.taskWasRemoved) return null;
  const edited = draft.topic.task, original = draft.originalTopic.task;
  if (sameTask(edited, original)) return live;
  if (!edited) return null;
  if (!live) return structuredClone(edited);
  const baseline = original ?? emptyTask(), candidate = { ...live };
  if ((edited.start ?? null) !== (baseline.start ?? null)) candidate.start = edited.start;
  if ((edited.due ?? null) !== (baseline.due ?? null)) candidate.due = edited.due;
  if (edited.assignee !== baseline.assignee) candidate.assignee = edited.assignee;
  return candidate;
}

function calendarDate(raw: string | null | undefined): number | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(raw?.slice(0, 10) ?? "");
  if (!match) return null;
  const year = Number(match[1]), month = Number(match[2]), day = Number(match[3]);
  const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
  const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return month >= 1 && month <= 12 && day >= 1 && day <= days[month - 1] ? year * 10000 + month * 100 + day : null;
}

function invalidTaskDates(candidate: TaskInfo | null | undefined, live: TaskInfo | null | undefined): boolean {
  const start = calendarDate(candidate?.start), due = calendarDate(candidate?.due);
  return start !== null && due !== null && due < start
    && ((candidate?.start ?? null) !== (live?.start ?? null) || (candidate?.due ?? null) !== (live?.due ?? null));
}

export function topicDetailsInvalidTaskDates(latestBook: Workbook, draft: TopicDetailsDraft): boolean {
  const current = sourceTopic(latestBook, draft.source);
  return !!current && invalidTaskDates(taskCandidate(current.topic.task, draft), current.topic.task);
}

/** Merge the native editor's actual field edits into the latest graph; the owner records one undo entry. */
export function applyTopicDetailsDraft(latestBook: Workbook, draft: TopicDetailsDraft): Workbook {
  const current = sourceTopic(latestBook, draft.source);
  if (!current || draft.originalTopic.id !== draft.source.topicID) throw new Error("This topic is no longer in the workbook.");
  const original = draft.originalTopic, edited = draft.topic, live = current.topic;
  const candidate = taskCandidate(live.task, draft);
  if (invalidTaskDates(candidate, live.task)) throw new Error("The due date must not precede the start date.");
  const editedProgress = !draft.taskWasRemoved && draft.taskProgressWasEdited && edited.task ? edited.task.progress : undefined;
  if (editedProgress !== undefined && (typeof editedProgress !== "number" || !Number.isInteger(editedProgress) || editedProgress < 0 || editedProgress > 100)) {
    throw new Error("Task progress must be an integer percentage from 0 to 100.");
  }

  const changed = new Map<number, Sheet>(), indexes = new Map<number, Map<string, Topic>>();
  const readSheet = (index: number) => changed.get(index) ?? latestBook.sheets[index];
  function mutableSheet(index: number): Sheet {
    let sheet = changed.get(index);
    if (!sheet) {
      sheet = structuredClone(latestBook.sheets[index]); changed.set(index, sheet);
      indexes.set(index, new Map(entries(sheet).map(row => [row.topic.id, row.topic])));
    }
    return sheet;
  }
  function writeTopic(index: number, id: string, patch: Partial<Topic>) {
    if (!Object.keys(patch).length) return;
    mutableSheet(index);
    const topic = indexes.get(index)?.get(id);
    if (!topic) throw new Error("The edited topic is no longer in its source sheet.");
    Object.assign(topic, structuredClone(patch));
  }

  const patch: Partial<Topic> = {};
  function set<K extends keyof Topic>(key: K, value: Topic[K]) {
    if (!equalValue(live[key] ?? null, value ?? null)) patch[key] = value;
  }
  if (edited.title !== original.title) set("title", edited.title);
  if (edited.notes !== original.notes) set("notes", edited.notes);
  if (draft.labelsText !== original.labels.join(", ")) set("labels", normalizeTopicDetailsLabels(draft.labelsText));
  if (!equalValue(edited.markers, original.markers)) set("markers", edited.markers);
  const link = edited.link ?? "", target = resolveTopicDetailsLink(latestBook, link);
  if (link !== (original.link ?? "") || draft.backlink) set("link", link.trim() ? target ? "xmind:#" + target : link.trim() : null);
  for (const field of ["equation", "callout"] as const) {
    if ((edited[field] ?? "") !== (original[field] ?? "")) set(field, edited[field] || null);
  }
  if (draft.imageWasEdited && (edited.image == null || !equalValue(edited.image, live.image))) {
    set("image", edited.image ?? null);
    set("extras", imageReplacementExtras(live, edited.image == null ? null : draft.imageIntrinsicSize));
  }
  if (!sameTask(candidate, live.task)) set("task", candidate ?? null);
  writeTopic(current.index, current.topic.id, patch);

  const originals = new Map(draft.originalBoundaries.map(boundary => [boundary.id, boundary]));
  for (const boundary of draft.boundaries) {
    const baseline = originals.get(boundary.id);
    const sheet = readSheet(current.index), index = sheet.boundaries.findIndex(value => value.id === boundary.id);
    if (!baseline || index < 0) continue;
    const latest = sheet.boundaries[index], update: Partial<Boundary> = {};
    if (boundary.title !== baseline.title && boundary.title !== latest.title) update.title = boundary.title;
    if ((boundary.lineStyle ?? null) !== (baseline.lineStyle ?? null)
      && (boundary.lineStyle ?? null) !== (latest.lineStyle ?? null)) update.lineStyle = boundary.lineStyle;
    if (Object.keys(update).length) Object.assign(mutableSheet(current.index).boundaries[index], update);
  }

  function locate(id: string) {
    for (let index = 0; index < latestBook.sheets.length; index++) {
      const rows = entries(readSheet(index)), row = rows.find(value => value.topic.id === id);
      if (row) return { index, rows, row };
    }
    return null;
  }
  if (draft.backlink && target && target !== current.topic.id) {
    const destination = locate(target), backlink = "xmind:#" + current.topic.id;
    if (destination && destination.row.topic.link !== backlink) writeTopic(destination.index, target, { link: backlink });
  }
  if (draft.revealTopicID) {
    const destination = locate(draft.revealTopicID);
    if (destination) {
      const rows = new Map(destination.rows.map(row => [row.topic.id, row]));
      for (let parent = destination.row.parent; parent; parent = rows.get(parent.id)?.parent ?? null) {
        if (parent.collapsed) writeTopic(destination.index, parent.id, { collapsed: false });
      }
    }
  }

  const request = typeof editedProgress === "number" ? { id: current.topic.id, progress: editedProgress } : undefined;
  const progressSheets = new Set(changed.keys());
  if (request) progressSheets.add(current.index);
  // MindStore.transact rolls up only changed sheets; normal rollup never creates tasks.
  for (const index of progressSheets) {
    const sheet = readSheet(index), updates = topicTaskProgressState([sheet.root, ...sheet.floating], index === current.index ? request : undefined).updates;
    for (const [id, task] of updates) writeTopic(index, id, { task });
  }
  if (!changed.size) return latestBook;
  return { ...latestBook, sheets: latestBook.sheets.map((sheet, index) => changed.get(index) ?? sheet) };
}
