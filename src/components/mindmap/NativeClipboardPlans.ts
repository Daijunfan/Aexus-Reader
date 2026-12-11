import type { Sheet, Topic, Workbook } from "../../types/aexus";
import type { ClipboardCapture, ClipboardPastePlan, MindmapClipboardImage, NativeClipboardSelection } from "../../types/mindmapClipboard";
import { imageReplacementExtras } from "./TopicImageMetadata";
import { topicTaskProgressState } from "./TopicTaskProgress";
import { entries, removeBranches, type Entry } from "./workbookEditing";

export interface NativeClipboardEdit {
  workbook: Workbook;
  sheet: Sheet;
  selectedIds: string[];
}

function sourceSheet(workbook: Workbook, sheetId: string): Sheet {
  const sheet = workbook.sheets.find(value => value.id === sheetId);
  if (!sheet) throw new Error("The clipboard worksheet is no longer available");
  return sheet;
}

function replacingSheet(workbook: Workbook, sheet: Sheet): Workbook {
  return {...workbook, sheets: workbook.sheets.map(value => value.id === sheet.id ? sheet : value)};
}

/** The sheet is already private to this edit; ordinary rollup never creates task records. */
function updateTaskProgress(sheet: Sheet, rows?: readonly Entry[]): void {
  const {updates} = topicTaskProgressState([sheet.root, ...sheet.floating]);
  if (!updates.size) return;
  for (const {topic} of rows ?? entries(sheet)) {
    const task = updates.get(topic.id);
    if (task && topic.task) topic.task = task;
  }
}

function sameMetadata(first: unknown, second: unknown): boolean {
  if (Object.is(first, second)) return true;
  if (Array.isArray(first) || Array.isArray(second)) {
    return Array.isArray(first) && Array.isArray(second) && first.length === second.length &&
      first.every((value, index) => sameMetadata(value, second[index]));
  }
  if (!first || !second || typeof first !== "object" || typeof second !== "object") return false;
  const left = first as Record<string, unknown>, right = second as Record<string, unknown>, keys = Object.keys(left);
  return keys.length === Object.keys(right).length && keys.every(key => Object.hasOwn(right, key) && sameMetadata(left[key], right[key]));
}

/** The capture contains original source IDs; the encoded topics already have fresh identities. */
export function planNativeClipboardCut(
  workbook: Workbook, selectedIds: readonly string[], capture: ClipboardCapture,
): NativeClipboardEdit | null {
  const original = sourceSheet(workbook, capture.sourceSheetId);
  const roots = capture.sourceRootIds.filter(id => id !== original.root.id);
  if (!roots.length) return null;
  const sheet = structuredClone(original), rows = entries(sheet);
  const existing = new Set(rows.map(row => row.topic.id));
  if (roots.some(id => !existing.has(id))) throw new Error("A captured clipboard branch is no longer in its source worksheet");
  removeBranches(sheet, roots, rows);
  // Native removeTopics prunes empty annotations after an actual branch removal.
  sheet.boundaries = sheet.boundaries.filter(boundary => boundary.topics.length > 0);
  const survivingRows = entries(sheet);
  updateTaskProgress(sheet, survivingRows);
  const survivors = new Set(survivingRows.map(row => row.topic.id));
  const selection = selectedIds.filter(id => survivors.has(id));
  return {
    workbook: replacingSheet(workbook, sheet), sheet,
    selectedIds: selection.length ? selection : [sheet.root.id],
  };
}

/** Backend owns identity, provenance and resource rebasing; this is one workbook merge. */
export function mergeNativeClipboardPaste(
  workbook: Workbook, sheetId: string, plan: ClipboardPastePlan,
): NativeClipboardEdit | null {
  sourceSheet(workbook, sheetId);
  if (plan.sheet.id !== sheetId) throw new Error("The clipboard paste plan belongs to another worksheet");
  if (!plan.insertedRootIds.length) return null;
  updateTaskProgress(plan.sheet);
  const next = replacingSheet(workbook, plan.sheet);
  return {
    workbook: {...next, resources: {...workbook.resources, ...plan.resources}, manifest: plan.manifest},
    sheet: plan.sheet, selectedIds: [...plan.insertedRootIds],
  };
}

/** Plain text is parsed by the backend, then follows the same rich paste planner. */
export function nativeClipboardForest(topics: Topic[]): NativeClipboardSelection {
  return {topics, relationships: [], boundaries: [], summaries: [], resources: {}, nativeExtras: {}, resourceManifest: {}};
}

/** A bitmap replaces existing topic media and reveals its ancestors in the same history entry. */
export function planNativeClipboardImage(
  workbook: Workbook, sheetId: string, primaryId: string | null, image: MindmapClipboardImage,
): NativeClipboardEdit | null {
  if (!image.pngBase64.trim() || !Number.isFinite(image.width) || !Number.isFinite(image.height) ||
      image.width <= 0 || image.height <= 0) return null;
  const original = sourceSheet(workbook, sheetId), sheet = structuredClone(original);
  const rows = entries(sheet), lookup = new Map(rows.map(row => [row.topic.id, row]));
  const target = (primaryId ? lookup.get(primaryId) : undefined) ?? lookup.get(sheet.root.id);
  if (!target) throw new Error("The clipboard image target is no longer in its worksheet");
  const extras = imageReplacementExtras(target.topic, image);
  let changed = target.topic.image !== image.pngBase64 || !sameMetadata(target.topic.extras, extras);
  target.topic.image = image.pngBase64;
  target.topic.extras = extras;
  for (let parent = target.parent; parent; parent = lookup.get(parent.id)?.parent ?? null) {
    if (parent.collapsed) changed = true;
    parent.collapsed = false;
  }
  // An equal bitmap still consumes the image representation and selects its topic,
  // but native value transactions do not create an empty history entry or roll up tasks.
  if (changed) updateTaskProgress(sheet, rows);
  return {
    workbook: changed ? replacingSheet(workbook, sheet) : workbook,
    sheet: changed ? sheet : original, selectedIds: [target.topic.id],
  };
}
