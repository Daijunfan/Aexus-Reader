import type { Sheet, Topic, Workbook } from "../../types/aexus";
import { entries, removeBranches } from "../mindmap/workbookEditing";
import { studySession } from "../mindmap/WorkbookSession";

const SOURCE_ARRAY_KEYS = ["aexus.margin.excerptIDs", "aexusMergedExcerptIDs", "mergedExcerptIDs"] as const;

function topicSourceIds(topic: Topic): string[] {
  const ids: string[] = [];
  const push = (value: unknown) => {
    if (typeof value === "string" && value && !ids.includes(value)) ids.push(value);
  };
  push(topic.extras.aexusExcerptID);
  push(topic.extras.excerptID);
  for (const key of SOURCE_ARRAY_KEYS) {
    const list = topic.extras[key];
    if (Array.isArray(list)) list.forEach(push);
  }
  const sources = topic.extras.aexusSources;
  if (Array.isArray(sources)) {
    for (const entry of sources) {
      if (entry && typeof entry === "object" && !Array.isArray(entry)) {
        push((entry as Record<string, unknown>).excerptID);
      }
    }
  }
  const details = topic.extras["aexus.margin.nodeDetails"];
  if (details && typeof details === "object" && !Array.isArray(details)) {
    const record = details as Record<string, unknown>;
    push(record.excerptID);
    if (Array.isArray(record.mergedExcerptIDs)) record.mergedExcerptIDs.forEach(push);
  }
  return ids;
}

function stripExcerptFromTopic(topic: Topic, excerptId: string): boolean {
  let changed = false;
  if (topic.extras.aexusExcerptID === excerptId) { delete topic.extras.aexusExcerptID; changed = true; }
  if (topic.extras.excerptID === excerptId) { delete topic.extras.excerptID; changed = true; }
  for (const key of SOURCE_ARRAY_KEYS) {
    const list = topic.extras[key];
    if (Array.isArray(list) && list.includes(excerptId)) {
      const next = list.filter(item => item !== excerptId);
      if (next.length) topic.extras[key] = next;
      else delete topic.extras[key];
      changed = true;
    }
  }
  const sources = topic.extras.aexusSources;
  if (Array.isArray(sources)) {
    const next = sources.filter(entry =>
      !(entry && typeof entry === "object" && !Array.isArray(entry) && (entry as Record<string, unknown>).excerptID === excerptId));
    if (next.length !== sources.length) {
      if (next.length) topic.extras.aexusSources = next;
      else delete topic.extras.aexusSources;
      changed = true;
    }
  }
  const details = topic.extras["aexus.margin.nodeDetails"];
  if (details && typeof details === "object" && !Array.isArray(details)) {
    const record = { ...(details as Record<string, unknown>) };
    let detailChanged = false;
    if (record.excerptID === excerptId) { record.excerptID = null; detailChanged = true; }
    if (Array.isArray(record.mergedExcerptIDs) && record.mergedExcerptIDs.includes(excerptId)) {
      record.mergedExcerptIDs = record.mergedExcerptIDs.filter(item => item !== excerptId);
      detailChanged = true;
    }
    if (detailChanged) {
      const remaining = topicSourceIds({ ...topic, extras: { ...topic.extras, "aexus.margin.nodeDetails": record } });
      if (record.excerptID === null && remaining.length > 0) {
        record.excerptID = remaining[0];
        topic.extras.aexusExcerptID = remaining[0];
      }
      topic.extras["aexus.margin.nodeDetails"] = record;
      changed = true;
    }
  }
  return changed;
}

export function removeExcerptFromWorkbook(book: Workbook, excerptId: string): Workbook | null {
  const next = structuredClone(book);
  let touched = false;
  for (const sheet of next.sheets) {
    if (applyExcerptRemovalToSheet(sheet, excerptId)) touched = true;
  }
  return touched ? next : null;
}

function applyExcerptRemovalToSheet(sheet: Sheet, excerptId: string): boolean {
  const rows = entries(sheet);
  const removeIds: string[] = [];
  let touched = false;
  for (const { topic } of rows) {
    const sources = topicSourceIds(topic);
    if (!sources.includes(excerptId)) continue;
    if (topic.id !== sheet.root.id && sources.length === 1 && topic.children.length === 0) {
      removeIds.push(topic.id);
      touched = true;
    } else if (stripExcerptFromTopic(topic, excerptId)) {
      touched = true;
    }
  }
  if (removeIds.length) removeBranches(sheet, removeIds);
  return touched;
}

export async function deleteStudyExcerptRecorded(studyId: string, excerptId: string): Promise<boolean> {
  const session = studySession(studyId);
  if (!session.hasActiveScope()) return false;
  if (!await session.flush()) return false;
  const before = session.snapshot();
  if (!before.book || before.conflict || before.dirty || before.saving) return false;
  const next = removeExcerptFromWorkbook(before.book, excerptId);
  if (!next) return false;
  const receipt = await session.applyReplacementResult(before.book, next, before.revision, undefined, undefined, {
    label: ["删除摘录", "Delete Excerpt"],
  });
  return receipt.committed && receipt.adopted;
}
